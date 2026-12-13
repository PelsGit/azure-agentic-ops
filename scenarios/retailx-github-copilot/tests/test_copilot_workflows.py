import json
import os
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


@pytest.mark.skipif(PWSH is None or shutil.which("git") is None, reason="pwsh and git are required")
@pytest.mark.parametrize(
    ("before", "after", "invalid_base", "valid"),
    [
        (None, ("primary", "baseline"), False, True),
        (None, ("legacy", "CHG-1"), False, False),
        (None, ("primary", "CHG-1"), False, False),
        (None, ("primary", "baseline"), True, False),
        (("primary", "baseline"), ("legacy", "CHG-1"), False, True),
        (("primary", "baseline"), ("legacy", "baseline"), False, False),
        (("legacy", "CHG-1"), ("primary", "CHG-1"), False, True),
        (("legacy", "CHG-1"), ("primary", "baseline"), False, False),
    ],
)
def test_ci_transition_step(tmp_path, before, after, invalid_base, valid):
    subprocess.run(["git", "init", "-q", str(tmp_path)], check=True)
    route_path = tmp_path / ROUTES
    route_path.parent.mkdir(parents=True)
    if before is not None:
        routes(route_path, *before)
    else:
        (tmp_path / "initial.txt").write_text("initial")
    subprocess.run(["git", "add", "."], cwd=tmp_path, check=True)
    subprocess.run(
        ["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
         "commit", "-qm", "base"], cwd=tmp_path, check=True,
    )
    base = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=tmp_path, text=True).strip()
    routes(route_path, *after)
    sync_path = tmp_path / SYNC.relative_to(ROOT)
    sync_path.parent.mkdir(parents=True)
    shutil.copyfile(SYNC, sync_path)
    step = load("ci").split(
        "      - name: Validate the route transition in this pull request\n", 1
    )[1]
    script = step.split("        run: |\n", 1)[1]
    script_path = tmp_path / "step.ps1"
    script_path.write_text("\n".join(line[10:] for line in script.splitlines()) + "\n")
    env = os.environ | {
        "BASE_SHA": "invalid-base" if invalid_base else base,
        "RUNNER_TEMP": str(tmp_path),
    }
    result = subprocess.run(
        [PWSH, "-NoProfile", "-File", str(script_path)],
        cwd=tmp_path, env=env, capture_output=True, text=True, timeout=60, check=False,
    )
    assert (result.returncode == 0) is valid, result.stdout + result.stderr


def test_alert_recipient_comes_from_private_session_never_azure_sign_in():
    script = (SCENARIO / "scripts" / "Invoke-CheckoutDemo.ps1").read_text(encoding="utf-8")
    helpers = (SCENARIO / "scripts" / "checkout" / "Checkout.Deployment.ps1").read_text(
        encoding="utf-8"
    )
    assert "[string]$AlertEmail = $env:RETAILTX_ALERT_EMAIL" in script
    assert "account.user.name" not in script and "userPrincipalName" not in script
    assert "function Resolve-CheckoutAlertEmail" in helpers
    assert r"'^[^\s<>@]+@[^\s<>@]+\.[^\s<>@]+$'" in helpers
    assert "never inferred from the Azure sign-in" in helpers
    resolve = script.index("Resolve-CheckoutAlertEmail -Candidate $AlertEmail")
    confirm = script.index("Deploy the checkout environment")
    account = script.index("'account', 'show'")
    assert resolve < confirm < account


def test_readme_requires_private_recipient_and_post_provision_verification():
    readme = (SCENARIO / "README.md").read_text(encoding="utf-8")
    assert "$env:RETAILTX_ALERT_EMAIL = '<approved-alert-recipient>'" in readme
    assert "<demo-alert-recipient>" not in readme
    assert "never infer it from the Azure sign-in" in readme
    assert "never commit, post, or save the address" in readme
    assert "pass\n`Preflight -WithArc`" in readme
    assert "in the same session before `Up`" in readme
    steps = ["ConfigureSre", "VerifySre", "EnableAlert", "Ready"]
    positions = [readme.index(f"& $demo {step}") for step in steps]
    assert positions == sorted(positions)
    assert "`ready=True`" in readme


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
