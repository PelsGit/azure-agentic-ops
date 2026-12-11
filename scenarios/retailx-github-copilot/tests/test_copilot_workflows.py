import json
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[3]
SCENARIO = ROOT / "scenarios" / "retailx-github-copilot"
WORKFLOWS = ROOT / ".github" / "workflows"
ROUTES = "scenarios/retailx-github-copilot/infra/checkout/price-routes.json"
SYNC = SCENARIO / "scripts" / "Sync-CheckoutRoutes.ps1"
NAMES = ["ci", "deploy", "fault"]
PWSH = shutil.which("pwsh")


def load(name):
    return (WORKFLOWS / f"retailx-github-copilot-{name}.yml").read_text(encoding="utf-8")


@pytest.mark.parametrize("name", NAMES)
def test_actions_are_pinned(name):
    for ref in re.findall(r"uses:\s*([^\s#]+)", load(name)):
        assert re.fullmatch(r"[\w.-]+/[\w.-]+@[0-9a-f]{40}", ref), ref


@pytest.mark.parametrize("name", NAMES)
def test_default_token_is_read_only(name):
    assert "\npermissions:\n  contents: read\n" in load(name)


def test_deploy_runs_after_reviewed_merge_behind_environment():
    text = load("deploy")
    assert f"  push:\n    branches: [main]\n    paths:\n      - {ROUTES}\n" in text
    assert "    if: github.ref == 'refs/heads/main'\n" in text
    assert "    environment: retailx-copilot-deploy\n" in text
    assert "      contents: read\n      id-token: write\n" in text
    assert "  cancel-in-progress: false\n" in text
    assert "Sync-CheckoutRoutes.ps1 $action" in text and "-Confirm:$false" in text


def test_fault_only_opens_a_pull_request():
    text = load("fault")
    assert "on:\n  workflow_dispatch:\n\n" in text
    assert "      contents: write\n      pull-requests: write\n" in text
    assert "gh pr create" in text and "--base main" in text
    for forbidden in ("azure/login", "id-token", "gh pr merge", "environment:"):
        assert forbidden not in text


def test_ci_validates_route_transitions():
    text = load("ci")
    assert "  pull_request:\n" in text
    assert "ValidateTransition" in text and "BASE_SHA" in text

def test_baseline_routes_are_healthy():
    routes = json.loads((ROOT / ROUTES).read_text(encoding="utf-8"))
    assert routes == {
        "PRICE_ROUTE_BE": "primary",
        "PRICE_ROUTE_NL": "primary",
        "ROUTE_CHANGE_REF": "baseline",
    }


def routes(path, be, ref):
    body = {"PRICE_ROUTE_BE": be, "PRICE_ROUTE_NL": "primary", "ROUTE_CHANGE_REF": ref}
    path.write_text(json.dumps(body))
    return path


@pytest.mark.skipif(PWSH is None, reason="pwsh is required")
@pytest.mark.parametrize(
    ("transition", "before", "after", "valid"),
    [
        ("Fault", ("primary", "baseline"), ("legacy", "CHG-1"), True),
        ("Fault", ("primary", "baseline"), ("legacy", "baseline"), False),
        ("Fix", ("legacy", "CHG-1"), ("primary", "CHG-1"), True),
        ("Fix", ("legacy", "CHG-1"), ("primary", "baseline"), False),
        ("Fix", ("primary", "baseline"), ("primary", "baseline"), False),
    ],
)
def test_offline_route_transition(tmp_path, transition, before, after, valid):
    previous = routes(tmp_path / "before.json", *before)
    current = routes(tmp_path / "after.json", *after)
    result = subprocess.run(
        [PWSH, "-NoProfile", "-File", str(SYNC), "ValidateTransition", "-Transition", transition,
         "-PreviousRoutesPath", str(previous), "-RoutesPath", str(current)],
        capture_output=True, text=True, timeout=60, check=False,
    )
    assert (result.returncode == 0) is valid, result.stdout + result.stderr
