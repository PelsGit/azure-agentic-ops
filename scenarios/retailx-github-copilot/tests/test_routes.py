"""Tests for the isolated GitOps route contract."""

import importlib.util
import json
from pathlib import Path

import pytest

SCENARIO = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location(
    "retailx_gh_routes", SCENARIO / "tools" / "check_routes.py"
)
routes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(routes)


def test_healthy_baseline_and_deliberate_fault(tmp_path):
    candidate = tmp_path / "routes.json"
    candidate.write_text(json.dumps({"PRICE_ROUTE_BE": "primary", "PRICE_ROUTE_NL": "primary"}))
    assert routes.main([str(candidate), "--healthy"]) == 0
    candidate.write_text(json.dumps({"PRICE_ROUTE_BE": "legacy", "PRICE_ROUTE_NL": "primary"}))
    assert routes.main([str(candidate)]) == 0
    assert routes.main([str(candidate), "--healthy"]) == 1


@pytest.mark.parametrize(
    "content",
    [
        '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_BE":"legacy","PRICE_ROUTE_NL":"primary"}',
        '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"legacy"}',
        '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary","OTHER":"value"}',
        '{"PRICE_ROUTE_BE":"primary"}',
        '{"PRICE_ROUTE_BE":false,"PRICE_ROUTE_NL":"primary"}',
        '[]',
    ],
)
def test_invalid_configurations_are_rejected(tmp_path, content):
    candidate = tmp_path / "routes.json"
    candidate.write_text(content, encoding="utf-8")
    assert routes.main([str(candidate)]) == 1
