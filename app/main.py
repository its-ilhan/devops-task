"""Small FastAPI service used for the DevOps assessment.

All configuration comes from environment variables:
  PORT          port to listen on            (default 8000)
  LOG_LEVEL     DEBUG|INFO|WARNING|ERROR     (default INFO)
  APP_ENV       environment name             (default local)
  APP_VERSION   version reported by "/"      (default 0.1.0)
"""

import json
import logging
import os
import sys
import time

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import (
    CONTENT_TYPE_LATEST,
    Counter,
    Histogram,
    generate_latest,
)

APP_VERSION = os.getenv("APP_VERSION", "0.1.0")
APP_ENV = os.getenv("APP_ENV", "local")
LOG_LEVEL = os.getenv("LOG_LEVEL", "INFO").upper()
PORT = int(os.getenv("PORT", "8000"))


class JsonFormatter(logging.Formatter):
    """Format every log record as one JSON object per line (easy for Loki)."""

    def format(self, record: logging.LogRecord) -> str:
        payload = {
            "time": self.formatTime(record, "%Y-%m-%dT%H:%M:%S%z"),
            "level": record.levelname.lower(),
            "message": record.getMessage(),
            "env": APP_ENV,
        }
        # Extra fields attached via logger.info(..., extra={...})
        for key in ("method", "path", "status", "duration_ms"):
            if hasattr(record, key):
                payload[key] = getattr(record, key)
        return json.dumps(payload)


def _setup_logging() -> logging.Logger:
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(JsonFormatter())
    logger = logging.getLogger("app")
    logger.handlers = [handler]
    logger.setLevel(LOG_LEVEL)
    logger.propagate = False
    return logger


log = _setup_logging()

REQUEST_COUNT = Counter(
    "http_requests_total", "Total HTTP requests", ["method", "path", "status"]
)
ERROR_COUNT = Counter(
    "http_errors_total", "Total HTTP responses with status >= 500", ["path"]
)
REQUEST_LATENCY = Histogram(
    "http_request_duration_seconds", "Request latency in seconds", ["path"]
)

app = FastAPI(title="devops-task", version=APP_VERSION)

# Only these paths are used as metric/log label values. Anything else is
# bucketed as "other" so a scanner hitting random URLs can't blow up the
# number of time series (label cardinality).
KNOWN_PATHS = {"/", "/health", "/metrics", "/boom"}


@app.middleware("http")
async def observe(request: Request, call_next):
    start = time.perf_counter()
    path = request.url.path if request.url.path in KNOWN_PATHS else "other"
    status = 500
    try:
        response = await call_next(request)
    except Exception as exc:  # noqa: BLE001 - last-resort handler, keeps logs JSON
        log.error(
            f"unhandled exception: {type(exc).__name__}: {exc}",
            extra={"method": request.method, "path": path},
        )
        response = JSONResponse({"detail": "internal server error"}, status_code=500)
    status = response.status_code
    try:
        return response
    finally:
        duration = time.perf_counter() - start
        REQUEST_COUNT.labels(request.method, path, str(status)).inc()
        REQUEST_LATENCY.labels(path).observe(duration)
        if status >= 500:
            ERROR_COUNT.labels(path).inc()
        if path != "/metrics":  # don't flood logs with Prometheus scrapes
            level = logging.ERROR if status >= 500 else logging.INFO
            log.log(
                level,
                "request handled",
                extra={
                    "method": request.method,
                    "path": path,
                    "status": status,
                    "duration_ms": round(duration * 1000, 2),
                },
            )


@app.get("/")
def root():
    return {
        "message": "Hello from DevOps Task!",
        "status": "running",
        "version": APP_VERSION,
    }


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.get("/boom")
def boom():
    """Deliberately fails. Used to demo the error-rate alert and dashboards."""
    raise RuntimeError("intentional failure for observability demo")


if __name__ == "__main__":
    import uvicorn

    # uvicorn handles SIGTERM itself: it stops accepting connections, finishes
    # in-flight requests, then exits (graceful shutdown).
    uvicorn.run(
        app,
        host="0.0.0.0",
        port=PORT,
        log_config=None,
        access_log=False,
        timeout_graceful_shutdown=10,
    )
