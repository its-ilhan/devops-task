# DevOps Task: build, ship, deploy and monitor a small web service

A small FastAPI service taken from source code to a containerized, tested, scanned,
deployable and observable state: Docker, GitHub Actions CI/CD, Terraform on AWS,
Kubernetes (kind), and a Prometheus/Grafana/Loki monitoring stack.

> **Status of verification (please read).** I am a fresher and I want to be upfront about what was tested.
> **Run and checked on my own machine (Docker Desktop on Windows):** the app and its tests, the Docker image build,
> `docker compose` with the health check, and the full observability stack (Prometheus, Grafana, Loki, Alloy,
> Node Exporter, cAdvisor) with the dashboards shown below.
> **Written and validated but NOT run:** the Terraform code (syntax-checked only, never planned or applied),
> the Kubernetes manifests (schema-validated against Kubernetes 1.31, never applied to a cluster), and the GitHub Actions
> workflows (not yet exercised end to end). Items marked ✅ below were checked; see [Limitations](#limitations).

## Contents

1. [Repository layout](#repository-layout)
2. [Architecture](#architecture)
3. [Prerequisites](#prerequisites)
4. [Run locally](#run-locally)
5. [Run the tests](#run-the-tests)
6. [Observability stack](#observability-stack)
7. [CI/CD](#cicd)
8. [Terraform (AWS)](#terraform-aws)
9. [Kubernetes](#kubernetes)
10. [Health script](#health-script)
11. [Design decisions](#design-decisions)
12. [Deployment and rollback strategy](#deployment-and-rollback-strategy)
13. [Security considerations](#security-considerations)
14. [Monthly cost estimate](#monthly-cost-estimate)
15. [What I would improve with more time](#what-i-would-improve-with-more-time)
16. [Use of AI tools](#use-of-ai-tools)
17. [Limitations](#limitations)

## Repository layout

```
app/                      FastAPI service (main.py, requirements.txt)
tests/                    Unit tests (pytest)
Dockerfile, .dockerignore Multi-stage, non-root, pinned image
docker-compose.yml        App on :8080 (health check, restart policy, limits)
docker-compose.monitoring.yml  Prometheus, Grafana, Loki, Alloy, Node Exporter, cAdvisor
monitoring/               Provisioned configs, alert rules and dashboard JSON
.github/workflows/        pr.yml (PR checks) and main.yml (build, push, deploy)
terraform/                EC2 + IAM + CloudWatch + S3 backend, staging/production tfvars
k8s/                      Kustomize manifests (Deployment, Service, Ingress, HPA, ...)
scripts/                  deploy.sh (SSM deploy), k8s-demo.sh (rolling update + rollback)
system_health.sh          Bash host health check
systemd/                  Timer + service (and a cron alternative) for the health script
```

## Architecture

```mermaid
flowchart LR
  dev[Developer] -->|push / PR| gh[GitHub]
  subgraph CI[GitHub Actions]
    pr[PR: ruff, pytest+coverage,<br/>hadolint, shellcheck,<br/>build + Trivy fail on CRITICAL]
    main[main: multi-arch build<br/>amd64+arm64, cache,<br/>tags: version-sha / version / sha]
  end
  gh --> pr
  gh --> main
  main -->|push| reg[(GHCR registry)]
  main -->|OIDC role, no keys| ssm[AWS SSM Run Command]
  ssm --> ec2[EC2: deploy-app<br/>pull, run, smoke test /health,<br/>auto-rollback]
  reg -->|pull| ec2
  ec2 -->|docker awslogs driver| cw[(CloudWatch Logs<br/>retention set)]

  subgraph K8S[Local Kubernetes: kind]
    ing[Ingress] --> svc[Service] --> pods[Deployment: 2+ pods<br/>HPA, probes, non-root, read-only FS]
  end
  reg -.->|image| pods

  subgraph OBS[docker compose: observability]
    app[app :8000] -->|/metrics| prom[Prometheus]
    ne[Node Exporter] --> prom
    cad[cAdvisor] --> prom
    app -->|JSON logs to stdout| alloy[Grafana Alloy<br/>Docker discovery]
    alloy --> loki[Loki]
    prom --> graf[Grafana :3000]
    loki --> graf
    prom -->|alert rules| graf
  end
```

## Prerequisites

| Tool | Used for | Notes |
|---|---|---|
| Docker + Docker Compose v2 | app, observability stack | Docker Desktop on Windows works (WSL2 backend) |
| Python 3.12 | tests/lint | only needed to run tests outside Docker |
| kind, kubectl | Kubernetes demo | `kind` 0.24+, `kubectl` 1.30+ |
| Terraform >= 1.10 | AWS provisioning | 1.10 is needed for native S3 state locking |
| AWS account + AWS CLI | Terraform / deploy | Free Tier is enough |
| shellcheck (optional) | lint scripts | also runs in CI |

## Run locally

```bash
cp .env.example .env            # then edit the Grafana password
docker compose up -d --build    # app only
curl localhost:8080/            # {"message":"Hello from DevOps Task!","status":"running","version":"0.1.0"}
curl localhost:8080/health
curl localhost:8080/metrics | head
```

Configuration is read from environment variables: `PORT` (8000), `LOG_LEVEL` (INFO),
`APP_ENV` (local), `APP_VERSION` (set at image build time). Logs are one JSON object per line on stdout.
`GET /boom` returns a 500 on purpose, so you can trigger errors for the monitoring demo.

**Image size:** ✅ **97.6 MB** on disk (**23.3 MB** compressed), measured with
`docker images devops-task:0.1.0` after `docker compose up -d --build`. The `/`, `/health` and `/metrics`
endpoints were checked on `localhost:8080` and the container reported `healthy`.

## Run the tests

```bash
python -m venv .venv && source .venv/bin/activate     # Windows: .venv\Scripts\activate
pip install -r app/requirements.txt -r requirements-dev.txt
ruff check .
pytest --cov=app --cov-report=term-missing
```

✅ 5 tests pass with 97% coverage. The tests cover `/`, `/health`, `/metrics` (request count, error
count and latency histogram present), error counting, and that unknown URLs do not create new
metric labels.

## Observability stack

```bash
docker compose -f docker-compose.yml -f docker-compose.monitoring.yml up -d --build
```

Open **http://localhost:3000** and log in with the `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD`
from your `.env`. The dashboards are in the folder **DevOps Task**.
Generate some traffic and errors:

```bash
for i in $(seq 1 200); do curl -s localhost:8080/ >/dev/null; done
for i in $(seq 1 30);  do curl -s localhost:8080/boom >/dev/null; done
```

| Component | Role | Reached by |
|---|---|---|
| Prometheus | scrapes app, Node Exporter, cAdvisor; evaluates alert rules; **7d / 2GB retention** | internal network only |
| Loki | stores logs; **7 day retention** (compactor retention enabled) | internal only |
| Grafana Alloy | Docker service discovery, parses JSON, ships to Loki | internal only |
| Node Exporter | host CPU/memory/disk/network | internal only |
| cAdvisor | per-container CPU/memory | internal only |
| Grafana | dashboards (provisioned from files) | **host port 3000, the only exposed port** |

### Dashboards (provisioned from `monitoring/grafana/dashboards/*.json`)

| Dashboard | Panels |
|---|---|
| **Application** | up, request rate, error rate %, p95; request rate by path; error rate; latency p50/p95/p99; **log volume by level and Loki error logs + all logs panels on the same page** |
| **Host** | CPU, memory, load, CPU by mode, disk % per filesystem, network rx/tx |
| **Containers** | CPU and memory per container, **memory as % of the configured limit**, network, start times |

Screenshots taken from my own running stack (`docs/screenshots/`):

![Application dashboard](docs/screenshots/application.png)
![Host dashboard](docs/screenshots/host.png)
![Containers dashboard](docs/screenshots/containers.png)

Data sources and dashboards are provisioned by files in `monitoring/grafana/provisioning/`; nothing is configured by hand in the UI.

### Log labels and cardinality

Loki indexes labels, so every distinct label value creates a new stream. I kept labels few and bounded:

| Field | How it is stored | Why |
|---|---|---|
| `container`, `service` | label | a handful of values (one per container) |
| `level` | label | 4 values (info/warning/error/...); the main filter during an incident |
| `path`, `method`, `status`, `duration_ms` | **structured metadata** (not indexed) | `path`/`status` could grow without bound. Still filterable: `{service="app"} \| path="/boom"` |

The app also collapses unknown URLs to `path="other"` before using them in metrics or logs, so a
scanner hitting random URLs cannot create unlimited time series.

### Alert rules (`monitoring/prometheus/alerts.yml`)

| Alert | Condition | `for` | Reasoning |
|---|---|---|---|
| AppInstanceDown (critical) | `up{job="app"} == 0` | 1m | 4 missed scrapes at 15s. Ignores one dropped scrape or a quick restart, but pages fast on a real outage |
| HighErrorRate (warning) | 5xx / all requests > 5% | 5m | 5% tolerates the odd failure on low traffic; 5m avoids flapping on short bursts |
| HostDiskUsageHigh (warning) | any filesystem > 80% | 10m | disks fill slowly, so a longer window costs nothing; 80% leaves time to act |
| ContainerMemoryNearLimit (warning) | working set > 90% of limit | 5m | close to an OOM kill; 5m filters short spikes; containers without a limit are excluded |
| HighLatencyP95 (warning) | p95 > 500 ms | 10m | users are slowed but it is not an outage |

✅ The rules file is valid YAML. ⚠️ I did **not** run `promtool check rules` (not available where I built this).
Run it yourself: `docker run --rm -v "$PWD/monitoring/prometheus:/p" --entrypoint promtool prom/prometheus:v3.0.1 check rules /p/alerts.yml`.
Prometheus is not published to the host, so check alert state in Grafana → Explore → Prometheus with the query `ALERTS`. To trigger `HighErrorRate`, keep calling `/boom` for more than 5 minutes.

### Walkthrough: "An error spike appears on the Application dashboard. How do you find the cause?"

1. **Confirm and scope it (Application dashboard, metrics).** The error-rate panel shows *which path* is failing (series are split by `path`) and *when it started*. The request-rate panel shows whether traffic changed at the same moment, and the latency panel shows whether the app also got slow.
2. **Correlate with logs on the same page.** Keep the same time range and look at "Log volume by level": a jump in `error` lines should line up with the spike. Open the **Error logs** panel (`{service="app", level="error"}`); the message names the exception and the `path`.
3. **Narrow with LogQL.** In Explore → Loki: `{service="app", level="error"} | path="/boom"` or `| status=500` filters by structured metadata.
4. **Check whether the cause is the platform, not the code.** Open the **Containers** dashboard: is memory near the limit (OOM/restarts)? is CPU pegged? Then **Host**: disk full, CPU, or memory pressure on the machine?
5. **Check whether it correlates with a deploy.** The app version is in `GET /` and the container start time is on the Containers dashboard. If the spike starts right after a restart, roll back (see below) and debug afterwards.
6. **Confirm the fix** on the same panels: the error rate returns to 0 and the `AppInstanceDown`/`HighErrorRate` alerts resolve.

### Hygiene, mounts and privileges

- Grafana credentials come from `.env` (`${GRAFANA_ADMIN_PASSWORD:?...}` makes Compose refuse to start without them). `.env` is git-ignored.
- All image versions are pinned (Prometheus 3.0.1, Grafana 11.4.0, Loki 3.3.2, Alloy 1.5.1, Node Exporter 1.8.2, cAdvisor 0.57.0).
- **Node Exporter:** mounts `/` read-only at `/host` and uses `pid: host`, so it reports the real host's disks and processes instead of the container's own view. No extra capabilities.
- **cAdvisor:** mounts `/`, `/var/run`, `/sys`, `/var/lib/docker` and `/dev/disk` **read-only** because it reads cgroup and Docker state; `/dev/kmsg` is passed as a device to read OOM-kill events. It is not `privileged`.
- **Alloy:** mounts `/var/run/docker.sock` read-only for service discovery and reading logs. Docker socket access is effectively root-equivalent on the host, so this is the most sensitive mount (see improvements).
- **cAdvisor version matters.** cAdvisor 0.49.1 could not read container metadata on Docker 29's containerd image store (`failed to identify the read-write layer ID`), so the Containers dashboard was empty on my machine. I upgraded to cAdvisor 0.57.0, which includes upstream support for the containerd image store.
- On Docker Desktop/WSL2 the "host" is the WSL2 VM, so host metrics describe that VM, and cAdvisor may need a restart or show IDs instead of container names on some versions.

## CI/CD

### `.github/workflows/pr.yml`: on every pull request

| Job | What |
|---|---|
| `lint-and-test` | ruff, pytest with coverage (fails under 80%), coverage summary in the job summary |
| `lint-docker-and-shell` | hadolint on the Dockerfile, shellcheck on every script |
| `build-and-scan` | builds the image (cached), **Trivy fails the PR on CRITICAL** vulnerabilities (unfixed ones ignored), HIGH reported only |

### `.github/workflows/main.yml`: on push to `main`

1. **build-and-push:** multi-arch (`linux/amd64`, `linux/arm64`) with GitHub Actions layer caching, pushed to **GHCR** using the built-in `GITHUB_TOKEN`.
2. **Tags:** every image gets `<version>-<short-sha>`, `<version>` and `sha-<full-sha>`. There is no `latest`. `version` = latest `vX.Y.Z` git tag with the commit count since that tag added to the patch number (default base `v0.1.0`).
3. **deploy:** assumes an AWS role through **GitHub OIDC** (no stored access keys), runs `scripts/deploy.sh` which sends an SSM command to the instance. On the instance `deploy-app` pulls the image, restarts the container, runs a smoke test against `/health` and **rolls back to the previous image if it fails**; the job then fails.

### Secrets and variables

| Name | Kind | Where it comes from |
|---|---|---|
| `GITHUB_TOKEN` | automatic | provided by Actions, used to push to GHCR |
| `AWS_DEPLOY_ROLE_ARN` | repo/environment **variable** | `terraform output github_deploy_role_arn` |
| `AWS_REGION` | **variable** | e.g. `ap-southeast-1` |
| `EC2_INSTANCE_ID` | **variable** | `terraform output instance_id` |

There are no long-lived secrets. Create a GitHub **Environment** called `production`, which the deploy job uses
(the IAM trust policy only accepts that environment, and you can add required reviewers as a manual approval gate).
After the first push, set the GHCR package visibility to **public** so the instance can pull it without credentials.

> A green PR run screenshot is added under `docs/` if the pipeline was exercised (see Limitations).

## Terraform (AWS)

What it creates (`terraform/`): EC2 (Amazon Linux 2023, IMDSv2 only, encrypted root volume) in the **default VPC**;
a security group that allows **only port 80 inbound** (no SSH, shell access is via SSM);
an IAM instance profile with **SSM core + write access to one log group only** (no static keys);
user data that installs Docker and runs the container; a **CloudWatch log group with retention**;
a GitHub OIDC deploy role limited to running commands on this one instance.

```bash
# 1. One-off: bucket for remote state (local state, run once)
cd terraform/bootstrap
terraform init && terraform apply -var bucket_name=<your-unique-bucket-name>

# 2. Edit terraform/envs/*.backend.hcl (bucket) and *.tfvars (its-ilhan values)

# 3. Staging
cd ..
terraform init -backend-config=envs/staging.backend.hcl
terraform plan  -var-file=envs/staging.tfvars
terraform apply -var-file=envs/staging.tfvars

# 4. Production (same code, different values and state key)
terraform init -reconfigure -backend-config=envs/production.backend.hcl
terraform apply -var-file=envs/production.tfvars

# 5. Clean up when you are done testing
terraform destroy -var-file=envs/<env>.tfvars
```

State is stored in S3 (versioned, encrypted, public access blocked) with **native S3 locking** (`use_lockfile = true`), so no DynamoDB table is needed.
The same code serves both environments through `envs/<env>.tfvars` and a separate state key.

⚠️ **Not verified by running:** I wrote this Terraform without access to Terraform/AWS, only parse-checked the syntax ✅.
**Not done:** `terraform validate`/`plan` and an apply were not run; see Limitations.

## Kubernetes

```bash
# Cluster with ports 80/443 mapped to localhost
kind create cluster --name devops --config k8s/kind-config.yaml

# Ingress controller and metrics-server (the HPA needs it)
kubectl apply -f https://kind.sigs.k8s.io/examples/ingress/deploy-ingress-nginx.yaml
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
kubectl -n kube-system patch deploy metrics-server --type=json \
  -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'   # kind only

# Build the image and load it into the cluster
docker build -t devops-task:0.1.0 .
kind load docker-image devops-task:0.1.0 --name devops

# Secret from a local, git-ignored file, then deploy
cp k8s/secret.env.example k8s/secret.env
kubectl apply -k k8s/
kubectl -n devops-task rollout status deployment/app

curl --resolve devops-task.localhost:80:127.0.0.1 http://devops-task.localhost/
# or without the ingress:  kubectl -n devops-task port-forward svc/app 8080:80
```

What the manifests do: **Deployment** with 2 replicas, `RollingUpdate` (`maxSurge: 1`, `maxUnavailable: 0`),
liveness and readiness probes on `/health`, CPU/memory requests and limits, a `preStop` sleep so the
Service stops routing before the pod gets SIGTERM; **securityContext**: non-root (UID 10001), read-only root
filesystem, all capabilities dropped, no privilege escalation, seccomp `RuntimeDefault`
(a small `emptyDir` is mounted at `/tmp`); **Service**, **Ingress**; **ConfigMap** for settings;
**HPA** on CPU (70%, 2 to 5 replicas); a **PodDisruptionBudget**.

**Secrets approach:** no secret value is in git. `kustomization.yaml` *generates* the Secret from `k8s/secret.env`,
which is git-ignored (`secret.env.example` shows the format). `API_TOKEN` is an example value the app does not use;
it demonstrates how the Secret is injected. For production see the EKS section.

### Zero-downtime rolling update and rollback

```bash
./scripts/k8s-demo.sh | tee docs/k8s-demo-output.txt
```

The script builds `0.2.0`, loads it into kind, runs `kubectl set image` while a loop sends 10 requests/second,
then runs `kubectl rollout undo` and prints how many requests failed (expected: 0).

> **Not run.** I did not have time to run this demo on a kind cluster, so there is no output to show.
> The manifests passed schema validation, and `scripts/k8s-demo.sh` is written to produce the evidence
> (rolling update 0.1.0 → 0.2.0, then rollback, counting failed requests) when run.

Useful commands: `kubectl -n devops-task rollout history deployment/app`, `kubectl -n devops-task get hpa`.

✅ All manifests pass `kubernetes-validate` against Kubernetes 1.31. They have **not** been applied to a real cluster by me.

### How this changes for production on EKS

| Concern | Local (kind) | EKS |
|---|---|---|
| Ingress | ingress-nginx on a NodePort mapping | AWS Load Balancer Controller creating an ALB (or ingress-nginx behind an NLB), TLS from ACM |
| Secrets | Secret generated from a local file | AWS Secrets Manager via External Secrets Operator or the Secrets Store CSI driver; encryption of Secrets with a KMS key |
| Pod AWS access | none | **IAM Roles for Service Accounts (IRSA)** or EKS Pod Identity, one least-privilege role per workload |
| Scaling nodes | fixed single node | Karpenter or Cluster Autoscaler so HPA scale-outs get nodes |
| Images | `kind load` | pulled from ECR/GHCR with a pinned digest; admission policy that requires signed images |
| Networking | single node | multi-AZ worker nodes in private subnets, NetworkPolicies, topology spread constraints |
| Observability | docker-compose stack | kube-prometheus-stack + Loki via Helm, Alertmanager routing |
| Config per env | one kustomization | Kustomize overlays or Helm values per environment, deployed via GitOps (Argo CD/Flux) |

## Health script

`system_health.sh` collects CPU, memory, disk usage for **every mounted filesystem**, load average and the top 5
processes by memory. It reads `/proc` directly, uses `set -euo pipefail`, and ✅ passes `shellcheck` with no warnings.

```bash
./system_health.sh --help
./system_health.sh                       # text output, appends to ./health_log.txt
./system_health.sh --json                # one JSON object per run
./system_health.sh --disk 80 --cpu 90 --mem 85 --log /var/log/health_log.txt
echo $?                                  # 0 healthy, 1 warning, 2 critical
```

- A metric is `[WARNING]` at its threshold and `[CRITICAL]` at threshold + 10 points (max 100).
  Load average above the number of cores is also a warning. Defaults: CPU 90, memory 85, disk 80.
- Exit codes: `0` healthy, `1` warning, `2` critical (`3` is used for bad arguments).
- **Log rotation:** when the log reaches 1 MB it is rotated to `.1` (older ones shift up) and 5 files are kept.
  ✅ tested with a 1.1 MB file.
- **Scheduling every 5 minutes:** systemd (`systemd/system-health.service` + `.timer`):
  ```bash
  sudo install -m 0755 system_health.sh /opt/devops-task/system_health.sh
  sudo cp systemd/system-health.* /etc/systemd/system/
  sudo systemctl daemon-reload && sudo systemctl enable --now system-health.timer
  ```
  or cron: `sudo cp systemd/system-health.cron /etc/cron.d/system-health`.
- **Webhook alert (bonus):** if `ALERT_WEBHOOK_URL` is set (Slack or Discord compatible) a message is posted on warning/critical.
  The URL is only ever read from the environment (for systemd: `/etc/default/system-health`).

## Design decisions

- **Python/FastAPI.** Quick to write and read, and `prometheus-client` makes the required metrics trivial. Request count, error count and a latency histogram are recorded in one middleware, so they cannot be forgotten on a new route.
- **Alpine vs distroless.** I used `python:3.12.8-alpine3.21` with exact version tags. Distroless has an even smaller attack surface (no shell), but the `HEALTHCHECK` needs Python anyway, debugging is harder, and I could not verify a digest to pin where I built this. Alpine gives a small image, a shell for debugging and fully pinned tags. With more time I would move to distroless pinned by digest. (musl can be an issue for some Python wheels; this app has pure-Python dependencies.)
- **Pinned bases, multi-stage build.** Dependencies are installed in a builder stage and only the installed packages are copied into the final image; no pip cache, no compilers, no tests in the final image.
- **EC2 vs ECS vs EKS.** For one small service, EC2 plus Docker is the simplest thing that is fully visible and costs the least on Free Tier. ECS Fargate would remove host management at a higher price; EKS adds a control plane cost (about $73/month) that a single service cannot justify. Kubernetes is demonstrated locally, as the task asks.
- **Deploy via SSM, not SSH.** No port 22 open, no key pairs to leak, every command is audited in AWS, and access is controlled by IAM.
- **Registry: GHCR.** Built-in `GITHUB_TOKEN`, no extra account or keys. Trade-off: the package must be public for an anonymous pull (the code is public anyway). With a private image, I would store a pull token in SSM Parameter Store (SecureString) and let the instance read it with its role.
- **Tagging:** `version-sha` is unique and traceable to a commit, `version` is human friendly, `sha-<full>` is exact. There is no `latest`; `latest` is mutable and makes rollbacks ambiguous.
- **Secrets:** nothing in git. CI uses GitHub OIDC (short-lived credentials), the instance uses its IAM role, Kubernetes generates the Secret from an ignored file, Grafana reads `.env`.
- **Terraform state locking:** S3 native locking (`use_lockfile`) avoids a DynamoDB table; requires Terraform 1.10+.
- **Log labels:** see [Log labels and cardinality](#log-labels-and-cardinality).
- **Prometheus rules over Grafana alerts:** rules live in a plain file next to the stack, are reviewable in a PR and are testable with `promtool`.

## Deployment and rollback strategy

**Release path:** feature branch → PR (lint, tests, coverage, hadolint, shellcheck, build, Trivy; all must pass) → merge to `main` →
build multi-arch image with unique tags → push to GHCR → deploy job (optionally behind a manual approval on the `production` environment) →
SSM runs `deploy-app` on the instance → smoke test on `/health`.

**Automatic rollback (EC2):** `deploy-app` remembers the last image that passed its smoke test. If the new container does not return
HTTP 200 on `/health` within about 30 seconds, it restarts the previous image and the pipeline fails, so a bad release never silently stays live.
A failed `docker pull` leaves the running container untouched.

**Manual rollback:** re-run the deploy workflow for an older commit (its image tags still exist), or send the SSM command
`deploy-app ghcr.io/<owner>/devops-task:<old-tag>`. On Kubernetes: `kubectl -n devops-task rollout undo deployment/app`.

**Known limit:** on a single EC2 instance, a deploy has a few seconds of downtime while the container restarts. Zero-downtime needs at least two instances behind a load balancer, or Kubernetes (shown above).

## Security considerations

- **Secrets:** no secrets in git or in the image. `.env` and `k8s/secret.env` are git-ignored; AWS access uses OIDC and instance roles, with no static access keys anywhere.
- **Image scanning:** Trivy on every PR blocks CRITICAL findings. Dockerfile linting by hadolint.
- **Image hardening:** non-root user (UID 10001), minimal base, no build tools in the final image, pinned versions, read-only root filesystem and all capabilities dropped (Compose, EC2 and Kubernetes).
- **IAM:** the instance role can only register with SSM and write to **one** log group. The GitHub deploy role can only run one SSM document on **one** instance, and only from this repository's `production` environment.
- **Network exposure:** EC2 exposes only port 80; no SSH. IMDSv2 is required. Locally only Grafana (3000) and the app (8080) are published; Prometheus, Loki, Alloy, Node Exporter and cAdvisor stay on the internal Docker network.
- **Known gaps:** HTTP only (no TLS), the default VPC is used, and the Alloy Docker-socket mount is powerful. See the next section.

## Monthly cost estimate

Rough, `ap-southeast-1` (Singapore) on-demand prices; confirm with the AWS Pricing Calculator.

| Item | Production | Staging |
|---|---|---|
| EC2 (t3.small / t3.micro, 24x7) | ~$19 | ~$10 (free for 12 months on a new account's Free Tier) |
| EBS 8 GB gp3 | ~$1 | ~$1 |
| Public IPv4 address | ~$3.65 | ~$3.65 |
| CloudWatch Logs (about 1 GB/month ingested) | ~$0.60 | ~$0.30 |
| S3 state bucket, SSM, data transfer (first 100 GB out free) | ~$0.10 | shared |
| **Total** | **≈ $25/month** | **≈ $15/month** |

Not included: a load balancer (~$18+/month) and a second instance, which production would want for high availability; an EKS control plane (~$73/month) if it moved to Kubernetes.

## What I would improve with more time

- Run this on a real AWS account and attach plan/apply/deploy evidence; run `promtool` and `terraform validate` in CI.
- Put the instance behind an ALB with HTTPS (ACM), run two instances across AZs for zero-downtime deploys, and use a private VPC with NAT/VPC endpoints instead of the default VPC.
- Image: distroless pinned by digest; sign images with Cosign and generate an SBOM in the pipeline.
- Alertmanager with routing to Slack/Discord; OpenTelemetry + Tempo for tracing; a Helm chart with staging and production values.
- Replace the Docker-socket mount for log collection with a safer approach (a socket proxy, or the Docker `loki` logging driver).
- Terraform: module split, `tflint`/`checkov` in CI, per-environment AWS accounts.
- Dependabot/Renovate for pinned versions; branch protection requiring the PR checks.
- A real `kube-prometheus-stack` deployment on the kind cluster.

## Use of AI tools

I used Claude (Anthropic's AI assistant) to build most of this project. I am a fresher and I was new to DevOps when I
received this task, so Claude wrote the first version of the code and configs and explained the reasoning. I ran the
application and the monitoring stack on my own machine, took the dashboard screenshots myself, and checked the results.
I did not run the Terraform or the Kubernetes demo. I am still studying each part, and I am happy to walk through
what I understand and to be honest about what I am still learning.

## Limitations

- Terraform (`terraform/`) has not been planned or applied; it has only been syntax-checked.
- The Kubernetes manifests (`k8s/`) are schema-validated but were not applied to a cluster; the rolling update and
  rollback demo was not run.
- The GitHub Actions workflows were written to the task's requirements but have not been verified by a full
  production deploy; the deploy job needs an AWS account that I did not set up.
- `promtool check rules` was not run on the alert rules (the YAML is valid and the stack loaded them).

_CI note: every pull request runs lint, unit tests with coverage, hadolint, shellcheck and a Trivy scan._
