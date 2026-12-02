#!/usr/bin/env bash
# Demonstrates a zero-downtime rolling update (0.1.0 -> 0.2.0) and a rollback.
# Prerequisites: a kind cluster with ingress-nginx and the app deployed (README,
# "Kubernetes" section). A background loop sends requests the whole time and we
# count failures: the expected result is 0.
set -euo pipefail

NS=devops-task
HOST=devops-task.localhost
LOG=$(mktemp)

echo "== Building and loading version 0.2.0 into kind"
docker build -q --build-arg APP_VERSION=0.2.0 -t devops-task:0.2.0 .
kind load docker-image devops-task:0.2.0

echo "== Current state"
kubectl -n "$NS" get deploy app
curl -fsS --resolve "$HOST:80:127.0.0.1" "http://$HOST/"; echo

echo "== Starting traffic generator (10 req/s)"
(
  while true; do
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 2 --resolve "$HOST:80:127.0.0.1" "http://$HOST/" || echo 000)
    echo "$code" >> "$LOG"
    sleep 0.1
  done
) &
LOADER=$!
trap 'kill $LOADER 2>/dev/null || true' EXIT
sleep 2

echo "== Rolling update to 0.2.0"
kubectl -n "$NS" set image deployment/app app=devops-task:0.2.0
kubectl -n "$NS" rollout status deployment/app --timeout=120s
curl -fsS --resolve "$HOST:80:127.0.0.1" "http://$HOST/"; echo
kubectl -n "$NS" rollout history deployment/app

echo "== Rolling back with kubectl rollout undo"
kubectl -n "$NS" rollout undo deployment/app
kubectl -n "$NS" rollout status deployment/app --timeout=120s
curl -fsS --resolve "$HOST:80:127.0.0.1" "http://$HOST/"; echo

sleep 2
kill "$LOADER" 2>/dev/null || true

total=$(wc -l < "$LOG")
failed=$(grep -vc '^200$' "$LOG" || true)
echo "== Result: $total requests sent during update + rollback, $failed failed"
rm -f "$LOG"
