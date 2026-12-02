from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app, raise_server_exceptions=False)


def test_root_returns_expected_payload():
    resp = client.get("/")
    assert resp.status_code == 200
    body = resp.json()
    assert body["message"] == "Hello from DevOps Task!"
    assert body["status"] == "running"
    assert "version" in body


def test_health_ok():
    resp = client.get("/health")
    assert resp.status_code == 200
    assert resp.json() == {"status": "ok"}


def test_metrics_exposes_required_series():
    client.get("/")
    resp = client.get("/metrics")
    assert resp.status_code == 200
    text = resp.text
    assert "http_requests_total" in text
    assert "http_errors_total" in text
    assert "http_request_duration_seconds_bucket" in text


def test_errors_are_counted():
    resp = client.get("/boom")
    assert resp.status_code == 500
    assert 'http_errors_total{path="/boom"}' in client.get("/metrics").text


def test_unknown_paths_do_not_create_new_label_values():
    client.get("/some/random/path")
    assert 'path="/some/random/path"' not in client.get("/metrics").text
