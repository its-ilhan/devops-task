# ---- Stage 1: build dependencies ------------------------------------------
FROM python:3.12.8-alpine3.21 AS builder
WORKDIR /build
COPY app/requirements.txt .
# --prefix installs into /install so we can copy only the finished packages
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

# ---- Stage 2: minimal runtime image ---------------------------------------
FROM python:3.12.8-alpine3.21

# Pull in security patches for OS packages (the pinned base image is older than
# the latest Alpine fixes; Trivy flagged OpenSSL and SQLite as CRITICAL).
RUN apk upgrade --no-cache

ARG APP_VERSION=0.1.0
ARG GIT_SHA=unknown
LABEL org.opencontainers.image.title="devops-task" \
      org.opencontainers.image.description="Small FastAPI service for the DevOps assessment" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.source="https://github.com/its-ilhan/devops-task" \
      org.opencontainers.image.licenses="MIT"

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    APP_VERSION=${APP_VERSION} \
    PORT=8000

# Non-root user with a fixed UID so Kubernetes runAsUser/runAsNonRoot can match it
RUN addgroup -g 10001 -S app && adduser -u 10001 -S -G app -H -s /sbin/nologin app

WORKDIR /srv
COPY --from=builder /install /usr/local
COPY --chown=app:app app ./app

USER 10001:10001
EXPOSE 8000

# No curl in the image: use Python's stdlib to call /health
HEALTHCHECK --interval=15s --timeout=3s --start-period=5s --retries=3 \
  CMD python -c "import os,urllib.request as u; u.urlopen('http://127.0.0.1:%s/health' % os.environ.get('PORT','8000'), timeout=2)" || exit 1

# Exec form so the app is PID 1 and receives SIGTERM directly
ENTRYPOINT ["python", "-m", "app.main"]
