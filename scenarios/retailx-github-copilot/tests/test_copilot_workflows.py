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


def test_incident_handoff_requires_manual_specialist_and_route_only_fix():
    profile = ".github/agents/retailx-checkout-engineer.agent.md"
    _, metadata, instructions = (ROOT / profile).read_text(encoding="utf-8").split("---", 2)
    assert load("ci").count(f"      - {profile}\n") == 2
    assert "disable-model-invocation: true" in metadata.splitlines()
    assert "target: github-copilot" in metadata.splitlines()
    instructions = " ".join(instructions.split())
    assert f"Change only `PRICE_ROUTE_BE` to `primary` in `{ROUTES}`" in instructions
    assert "ValidateTransition -Transition Fix" in instructions
    assert "stop without editing" in instructions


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


@pytest.mark.skipif(PWSH is None, reason="pwsh is required")
def test_declared_routes_are_valid():
    result = subprocess.run(
        [PWSH, "-NoProfile", "-File", str(SYNC), "Validate",
         "-RoutesPath", str(ROOT / ROUTES)],
        capture_output=True, text=True, timeout=30, check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr


@pytest.mark.skipif(PWSH is None, reason="pwsh is required")
@pytest.mark.parametrize(("be", "ref", "valid"), [
    ("primary", "baseline", True),
    ("primary", "CHG-3", True),
    ("legacy", "CHG-3", False),
    ("primary", "", False),
    ("primary", "bad reference", False),
])
def test_fresh_deployment_requires_healthy_declared_routes(tmp_path, be, ref, valid):
    route_path = routes(tmp_path / "routes.json", be, ref)
    helper = SCENARIO / "scripts" / "checkout" / "Checkout.Deployment.ps1"
    script = tmp_path / "validate.ps1"
    script.write_text(
        "param($repository, $helper, $routes)\n"
        "$ErrorActionPreference = 'Stop'\n"
        ". $helper\n"
        "Assert-CheckoutInitialRoutes -RoutesPath $routes\n",
        encoding="utf-8",
    )
    result = subprocess.run(
        [PWSH, "-NoProfile", "-File", str(script), str(SCENARIO), str(helper), str(route_path)],
        capture_output=True, text=True, timeout=30, check=False,
    )
    assert (result.returncode == 0) is valid, result.stdout + result.stderr


@pytest.mark.skipif(PWSH is None, reason="pwsh is required")
@pytest.mark.parametrize(("be", "ref", "foreign", "drift", "ok"), [
    ("primary", "baseline", False, False, True),
    ("legacy", "CHG-1", False, False, True),
    ("primary", "CHG-1", False, False, True),
    ("primary", "baseline", True, False, False),
    ("primary", "baseline", False, True, False),
    ("legacy", "CHG-1", False, True, False),
])
def test_route_check_uses_scoped_site_read_without_publishing_credentials(
    tmp_path, be, ref, foreign, drift, ok
):
    source = SYNC.read_text(encoding="utf-8")
    marker = (
        "Import-Module (Join-Path $PSScriptRoot "
        "'..\\..\\..\\scripts\\Azure.Common.psm1') -Force"
    )
    assert source.count(marker) == 1
    mock = """
function Invoke-RetailAzure {
    param([guid]$SubscriptionId, [string[]]$Arguments)
    if ($Arguments[0] -ceq 'rest') {
        $uri = $Arguments[[array]::IndexOf($Arguments, '--url') + 1]
        $expected = "/subscriptions/$SubscriptionId/resourceGroups/" +
            'rg-retailxgh-checkout-demo01-swedencentral/providers/Microsoft.Web/sites/' +
            'app-rxgh-checkout-demo01-abcdef?api-version=2024-11-01'
        if ($Arguments[1] -cne '--method' -or $Arguments[2] -cne 'get' -or
            $uri -cne $expected) {
            throw 'Unexpected site request.'
        }
        return @{ name = 'app-rxgh-checkout-demo01-abcdef'; hostName = 'example.invalid'
            demo = $(if ($env:FOREIGN -eq '1') { 'other' } else { 'retailx-github-copilot' })
            component = 'checkout-web'; managedBy = 'invoke-retailxgh-checkout' }
    }
    if (($Arguments[0..3] -join ' ') -cne 'webapp config appsettings list') {
        throw 'Unexpected Azure request.'
    }
    return @(@{ name = 'PRICE_ROUTE_BE'; value = $env:LIVE_BE },
        @{ name = 'PRICE_ROUTE_NL'; value = 'primary' },
        @{ name = 'ROUTE_CHANGE_REF'; value = $env:LIVE_REF })
}
"""
    script = tmp_path / "sync.ps1"
    script.write_text(source.replace(marker, mock), encoding="utf-8")
    declared = routes(tmp_path / "routes.json", be, ref)
    live_be = ("legacy" if be == "primary" else "primary") if drift else be
    result = subprocess.run(
        [PWSH, "-NoProfile", "-File", str(script), "Check",
         "-SubscriptionId", "00000000-0000-0000-0000-000000000001",
         "-ResourceGroup", "rg-retailxgh-checkout-demo01-swedencentral",
         "-WebAppName", "app-rxgh-checkout-demo01-abcdef",
         "-RoutesPath", str(declared)],
        env=os.environ | {
            "FOREIGN": str(int(foreign)), "LIVE_BE": live_be, "LIVE_REF": ref,
        },
        capture_output=True, text=True, timeout=30, check=False,
    )
    assert (result.returncode == 0) is ok, result.stdout + result.stderr
    if foreign:
        assert "refusing" in result.stderr
    if drift:
        assert "differ" in result.stderr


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
