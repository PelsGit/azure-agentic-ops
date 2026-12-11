"""Validate the only deployable route configuration for this scenario."""

import argparse
import json
import sys
from pathlib import Path

DEFAULT = Path(__file__).resolve().parents[1] / "deploy" / "price-routes.json"


def _unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate key: {key}")
        result[key] = value
    return result


def read_routes(path):
    """Read and validate a configuration without accepting duplicate keys."""
    data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=_unique_pairs)
    if not isinstance(data, dict) or set(data) != {"PRICE_ROUTE_BE", "PRICE_ROUTE_NL"}:
        raise ValueError("configuration must contain exactly PRICE_ROUTE_BE and PRICE_ROUTE_NL")
    if data["PRICE_ROUTE_BE"] not in ("primary", "legacy"):
        raise ValueError("PRICE_ROUTE_BE must be primary or legacy")
    if data["PRICE_ROUTE_NL"] != "primary":
        raise ValueError("PRICE_ROUTE_NL must remain primary")
    return data


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", nargs="?", type=Path, default=DEFAULT)
    parser.add_argument("--healthy", action="store_true", help="require both routes primary")
    args = parser.parse_args(argv)
    try:
        routes = read_routes(args.path)
        if args.healthy and routes["PRICE_ROUTE_BE"] != "primary":
            raise ValueError("healthy configuration requires the primary Belgian route")
    except (OSError, ValueError) as exc:
        print(f"Invalid route configuration: {exc}", file=sys.stderr)
        return 1
    print("Route configuration is valid.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
