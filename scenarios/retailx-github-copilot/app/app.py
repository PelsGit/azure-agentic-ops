"""Synthetic checkout service with selectable in-process price backends."""

import json
import logging
import os
import sys
import time
from dataclasses import dataclass
from datetime import UTC, datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

PRIMARY_DELAY_SECONDS = 0.02
LEGACY_DELAY_SECONDS = 1.5

logger = logging.getLogger("retailx_github_copilot.checkout")
if not logger.handlers:
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(logging.Formatter("%(message)s"))
    logger.addHandler(handler)
logger.setLevel(logging.INFO)
logger.propagate = False


@dataclass(frozen=True)
class Config:
    routes: dict[str, str]

    @classmethod
    def from_env(cls) -> "Config":
        routes = {
            country: os.environ.get(f"PRICE_ROUTE_{country}", "primary")
            for country in ("BE", "NL")
        }
        for country, route in routes.items():
            if route not in ("primary", "legacy"):
                raise ValueError(f"PRICE_ROUTE_{country} must be 'primary' or 'legacy'")
        return cls(routes=routes)


def price(route: str) -> int:
    """Return a synthetic price in euro cents after the selected backend's delay."""
    time.sleep(PRIMARY_DELAY_SECONDS if route == "primary" else LEGACY_DELAY_SECONDS)
    return 1250


class CheckoutServer(ThreadingHTTPServer):
    def __init__(self, address: tuple[str, int], config: Config):
        self.config = config
        super().__init__(address, CheckoutHandler)

    def handle_error(self, request: object, client_address: object) -> None:
        logger.error('{"event":"http_handler_error","success":false}')


class CheckoutHandler(BaseHTTPRequestHandler):
    server: CheckoutServer

    def log_message(self, format: str, *args: object) -> None:
        # Do not log raw URLs or client addresses, including invalid requests.
        return

    def send_json(self, status: int, data: dict[str, object]) -> None:
        body = json.dumps(data, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        request = urlsplit(self.path)
        if request.path == "/healthz":
            self.send_json(200, {"status": "healthy"})
            return
        if request.path != "/checkout":
            self.send_json(404, {"error": "not found"})
            return

        query = parse_qs(request.query, keep_blank_values=True)
        countries = query.get("country", [])
        if len(countries) != 1 or countries[0] not in self.server.config.routes:
            self.send_json(400, {"error": "country must be BE or NL"})
            return

        country = countries[0]
        route = self.server.config.routes[country]
        start = time.monotonic()
        success = False
        try:
            total_cents = price(route)
            success = True
        except Exception:
            total_cents = None
        duration_ms = round((time.monotonic() - start) * 1000, 3)
        event = {
            "timestamp": datetime.now(UTC).isoformat(),
            "event": "checkout",
            "country": country,
            "route": route,
            "duration_ms": duration_ms,
            "success": success,
        }
        if not success:
            event["error"] = "price_backend_failure"
            logger.error(json.dumps(event, separators=(",", ":")))
            self.send_json(500, {"error": "checkout unavailable"})
            return
        logger.info(json.dumps(event, separators=(",", ":")))
        self.send_json(
            200,
            {
                "status": "success",
                "synthetic": True,
                "country": country,
                "route": route,
                "duration_ms": duration_ms,
                "currency": "EUR",
                "total_cents": total_cents,
            },
        )


def main() -> None:
    config = Config.from_env()
    port = int(os.environ.get("PORT", "8000"))
    server = CheckoutServer(("0.0.0.0", port), config)
    try:
        server.serve_forever()
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
