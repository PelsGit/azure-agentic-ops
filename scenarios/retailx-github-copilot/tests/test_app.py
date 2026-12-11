"""Offline tests for the standalone synthetic checkout application."""

import importlib.util
import io
import json
import sys
import threading
import time
from contextlib import contextmanager
from http.client import HTTPConnection
from pathlib import Path

import pytest

APP_PATH = Path(__file__).parents[1] / "app" / "app.py"
spec = importlib.util.spec_from_file_location("retailx_copilot_checkout", APP_PATH)
assert spec is not None and spec.loader is not None
app = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = app
spec.loader.exec_module(app)


@contextmanager
def running_server(config):
    server = app.CheckoutServer(("127.0.0.1", 0), config)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server.server_address[1]
    finally:
        server.shutdown()
        thread.join(timeout=3)
        server.server_close()


def get(port, path):
    conn = HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        conn.request("GET", path)
        response = conn.getresponse()
        return response.status, json.loads(response.read())
    finally:
        conn.close()


@pytest.fixture(autouse=True)
def clear_routes(monkeypatch):
    monkeypatch.delenv("PRICE_ROUTE_BE", raising=False)
    monkeypatch.delenv("PRICE_ROUTE_NL", raising=False)


def test_defaults_health_and_checkout(monkeypatch):
    stream = io.StringIO()
    monkeypatch.setattr(app.logger.handlers[0], "stream", stream)
    with running_server(app.Config.from_env()) as port:
        assert get(port, "/healthz") == (200, {"status": "healthy"})
        for index, country in enumerate(("BE", "NL")):
            status, body = get(port, f"/checkout?country={country}")
            assert status == 200
            assert body["status"] == "success"
            assert body["synthetic"] is True
            assert body["country"] == country
            assert body["route"] == "primary"
            assert body["total_cents"] == 1250
            assert body["currency"] == "EUR"
            assert body["duration_ms"] >= 0
            record = json.loads(stream.getvalue().splitlines()[index])
            assert record["event"] == "checkout"
            assert record["country"] == country
            assert record["route"] == "primary"
            assert record["success"] is True
            assert record["duration_ms"] == body["duration_ms"]
            assert record["timestamp"]
    assert len(stream.getvalue().splitlines()) == 2


def test_price_backends_use_different_delays(monkeypatch):
    delays = []
    monkeypatch.setattr(app.time, "sleep", delays.append)
    assert app.price("primary") == app.price("legacy") == 1250
    assert delays == [0.02, 1.5]


def test_be_legacy_is_slow_while_nl_stays_primary(monkeypatch):
    monkeypatch.setenv("PRICE_ROUTE_BE", "legacy")
    monkeypatch.setattr(app, "PRIMARY_DELAY_SECONDS", 0.001)
    monkeypatch.setattr(app, "LEGACY_DELAY_SECONDS", 0.1)
    messages = []
    monkeypatch.setattr(app.logger, "info", messages.append)
    with running_server(app.Config.from_env()) as port:
        start = time.monotonic()
        status_be, be = get(port, "/checkout?country=BE")
        observed_be_ms = (time.monotonic() - start) * 1000
        status_nl, nl = get(port, "/checkout?country=NL")
    assert status_be == status_nl == 200
    assert be["route"] == "legacy"
    assert nl["route"] == "primary"
    assert observed_be_ms >= 90
    assert be["duration_ms"] >= 90
    assert [(json.loads(m)["country"], json.loads(m)["route"]) for m in messages] == [
        ("BE", "legacy"),
        ("NL", "primary"),
    ]


def test_default_legacy_be_crosses_alert_threshold_while_nl_does_not(monkeypatch):
    monkeypatch.setenv("PRICE_ROUTE_BE", "legacy")
    with running_server(app.Config.from_env()) as port:
        start = time.monotonic()
        status, be = get(port, "/checkout?country=BE")
        observed_be_ms = (time.monotonic() - start) * 1000
        assert status == 200
        assert be["route"] == "legacy"
        assert be["duration_ms"] > 1000
        assert observed_be_ms > 1000

        # Allow a few observations in case a heavily loaded host pauses one request.
        nl_timings = []
        for _ in range(3):
            start = time.monotonic()
            status, nl = get(port, "/checkout?country=NL")
            observed_nl_ms = (time.monotonic() - start) * 1000
            assert status == 200
            assert nl["route"] == "primary"
            nl_timings.append((nl["duration_ms"], observed_nl_ms))
            if nl["duration_ms"] < 1000 and observed_nl_ms < 1000:
                break
        assert any(service < 1000 and observed < 1000 for service, observed in nl_timings), (
            f"No fast NL request observed on this host: {nl_timings}"
        )


def test_invalid_config_and_requests(monkeypatch):
    monkeypatch.setenv("PRICE_ROUTE_BE", "unknown")
    with pytest.raises(ValueError, match="PRICE_ROUTE_BE"):
        app.Config.from_env()
    monkeypatch.setenv("PRICE_ROUTE_BE", "primary")
    monkeypatch.setenv("PRICE_ROUTE_NL", "unknown")
    with pytest.raises(ValueError, match="PRICE_ROUTE_NL"):
        app.Config.from_env()
    monkeypatch.setenv("PRICE_ROUTE_NL", "primary")
    messages = []
    monkeypatch.setattr(app.logger, "info", messages.append)
    with running_server(app.Config.from_env()) as port:
        for path in ("/checkout", "/checkout?country=", "/checkout?country=be",
                     "/checkout?country=BE&country=NL"):
            assert get(port, path)[0] == 400
        assert get(port, "/unknown")[0] == 404
    assert messages == []


def test_failed_backend_is_reported_without_internal_details(monkeypatch):
    def fail(_route):
        raise RuntimeError("internal detail")

    monkeypatch.setattr(app, "price", fail)
    errors = []
    infos = []
    monkeypatch.setattr(app.logger, "error", errors.append)
    monkeypatch.setattr(app.logger, "info", infos.append)
    with running_server(app.Config.from_env()) as port:
        status, body = get(port, "/checkout?country=BE&extra=private")
    assert status == 500
    assert body == {"error": "checkout unavailable"}
    assert infos == []
    assert len(errors) == 1
    record = json.loads(errors[0])
    assert record["country"] == "BE"
    assert record["route"] == "primary"
    assert record["success"] is False
    assert record["error"] == "price_backend_failure"
    assert record["duration_ms"] >= 0
    assert "private" not in errors[0]
    assert "internal detail" not in errors[0]
