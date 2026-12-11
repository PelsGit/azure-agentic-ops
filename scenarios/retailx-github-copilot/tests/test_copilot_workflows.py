"""Offline security and route contracts for the standalone checkout code loop."""

import builtins
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import textwrap
import urllib.request
import uuid
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[3]
SCENARIO = ROOT / "scenarios" / "retailx-github-copilot"
WORKFLOWS = ROOT / ".github" / "workflows"
ROUTE = "scenarios/retailx-github-copilot/infra/checkout/price-routes.json"
SYNC = SCENARIO / "scripts" / "Sync-CheckoutRoutes.ps1"
HEAD = "a" * 40
BASE = "b" * 40
REPO = "example/repo"


def workflow(name):
    return (WORKFLOWS / f"retailx-github-copilot-{name}.yml").read_text(encoding="utf-8")


def python_blocks(name):
    blocks = re.findall(r"(?ms)^          python - <<'PY'\n(.*?)^          PY$", workflow(name))
    return [textwrap.dedent(block) for block in blocks]


@pytest.mark.parametrize("name", ["ci", "test", "test-deploy", "release"])
def test_actions_are_pinned_and_scripts_have_no_expressions(name):
    source = workflow(name)
    assert "permissions:\n  contents: read" in source and "timeout-minutes:" in source
    for action in re.findall(r"^\s*(?:-\s*)?uses:\s*(.+)$", source, re.M):
        assert re.fullmatch(r"[\w.-]+/[\w./-]+@[0-9a-f]{40} # v[\w.-]+", action)
    for block in python_blocks(name):
        assert "${{" not in block
    if "actions/checkout@" in source:
        assert "persist-credentials: false" in source
    assert "demo/checkout" not in source and "checkout-deploy" not in source


def test_workflow_boundaries_and_routes():
    ci, gate, test, release = (workflow(x) for x in ("ci", "test", "test-deploy", "release"))
    assert "--healthy" not in ci and "Sync-CheckoutRoutes.ps1 Validate" in ci
    assert f"      - {ROUTE}" in gate
    assert "retailx-copilot-test-deploy" in gate
    for forbidden in ("id-token:", "environment:", ": write", "azure/login", "secrets."):
        assert forbidden not in gate
    assert 'workflows: ["Retailx GitHub Copilot test gate"]' in test
    assert 'gate[0]["conclusion"] != "success"' in test
    assert "environment: retailx-copilot-test" in test
    assert "environment: retailx-copilot-prod" in release
    assert "branches: [main]" in release and f"      - {ROUTE}" in release
    assert "pull_request:" not in release and "workflow_dispatch:" not in release
    for source in (test, release):
        assert "ref: refs/heads/main" in source and "id-token: write" in source
        assert "cancel-in-progress: false" in source
        assert "['PRICE_ROUTE_BE']" not in source or "price-routes.json" in source
        assert "scenario" not in source or "retailx-github-copilot" in source
    assert '"-Healthy"' in python_blocks("test-deploy")[1]
    assert "retailx-copilot-demo-head-test" in release
    assert '"POST"' in python_blocks("test-deploy")[0]
    assert '"PATCH"' in python_blocks("test-deploy")[2]


def test_shared_demo_mutations_are_blocked_before_azure_authentication():
    for name in ("test-deploy", "release"):
        source = workflow(name)
        job = "begin" if name == "test-deploy" else "release"
        assert re.search(rf"(?m)^  {job}:\n(?:    #.*\n)*    if: \$\{{\{{ false \}}\}}$", source)
        guard = source.index("Block demo mutation until shared lease and journal exist")
        login = source.index("azure/login@")
        assert guard < login and "exit 1" in source[guard:login]
        assert "retailx-copilot-demo-target" in source
        assert "RETAILX_PEER_APP_RESOURCE_ID" not in source


@pytest.mark.parametrize(
    ("action", "message"),
    [("Apply", "cross-runner lease"),
     ("VerifyProvenance", "do not authenticate its writer")],
)
def test_shared_route_apply_and_unauthenticated_proof_are_blocked(action, message):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    result = subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SYNC), action],
        capture_output=True, text=True, timeout=30, check=False,
    )
    assert result.returncode != 0
    assert message in result.stderr


@pytest.mark.parametrize("action", ["Provision", "Remove"])
def test_identity_mutation_is_blocked_without_shared_lease(action):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    identity = SCENARIO / "scripts" / "Invoke-CheckoutDeployIdentity.ps1"
    result = subprocess.run(
        [pwsh, "-NoProfile", "-File", str(identity), action,
         "-SubscriptionId", "11111111-1111-1111-1111-111111111111", "-Stage", "test",
         "-EnvironmentName", "demo01", "-Repository", REPO],
        capture_output=True, text=True, timeout=30, check=False,
    )
    assert result.returncode != 0
    assert "shared demo target lease" in result.stderr


@pytest.mark.parametrize(
    "case", ["success", "prior_drift", "owner_drift", "timeout",
             "accepted", "wrong_receipt", "wrong_route"],
)
def test_one_shot_route_put_preserves_settings_and_never_retries(case):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    script = r"""
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    $tokens=$null; $errors=$null
    $ast=[System.Management.Automation.Language.Parser]::ParseFile(
        $env:SYNC_PATH,[ref]$tokens,[ref]$errors)
    $node=$ast.FindAll({param($x)
        $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $x.Name -ceq 'Invoke-OneShotRouteUpdate'},$true)
    . ([scriptblock]::Create($node[0].Extent.Text))
    $SubscriptionId=[guid]'11111111-1111-1111-1111-111111111111'
    $appId="/subscriptions/$SubscriptionId/resourceGroups/rg/providers/Microsoft.Web/sites/app"
    $keys=@('PRICE_ROUTE_BE','PRICE_ROUTE_NL','ROUTE_CHANGE_REF')
    $prior=@{PRICE_ROUTE_BE='legacy';PRICE_ROUTE_NL='primary';ROUTE_CHANGE_REF='CHG-old'}
    $desired=@{PRICE_ROUTE_BE='primary';PRICE_ROUTE_NL='primary';ROUTE_CHANGE_REF='CHG-new'}
    $requestId=[guid]'22222222-2222-2222-2222-222222222222'
    $script:methods=@()
    function Invoke-RetailAzure { param($SubscriptionId,$Arguments,$TimeoutSeconds)
        return @{accessToken='synthetic-token'}
    }
    function Assert-ScenarioTarget {
        if ($env:CASE -eq 'owner_drift') { throw 'Synthetic owner drift.' }
    }
    function Invoke-WebRequest {
        param($Authentication,$Token,$MaximumRedirection,$MaximumRetryCount,[switch]$NoProxy,
            $TimeoutSec,[switch]$SkipHttpErrorCheck,$Method,$Uri,$Headers,$ContentType,$Body)
        if ($Authentication -cne 'Bearer' -or $Token -isnot [securestring] -or
            $MaximumRedirection -ne 0 -or $MaximumRetryCount -ne 0 -or -not $NoProxy -or
            -not $SkipHttpErrorCheck) { throw 'Unsafe request configuration.' }
        $script:methods+=@($Method)
        if ($Method -ceq 'POST') {
            $properties=@{PRICE_ROUTE_BE='legacy';PRICE_ROUTE_NL='primary'
                ROUTE_CHANGE_REF='CHG-old';OTHER_SETTING='synthetic-value'}
            if ($env:CASE -eq 'prior_drift') { $properties.PRICE_ROUTE_BE='primary' }
            return @{StatusCode=200; Content=(@{id="$appId/config/appsettings"
                properties=$properties} | ConvertTo-Json -Compress)}
        }
        if ($Method -cne 'PUT' -or $Headers['x-ms-client-request-id'] -cne $requestId.ToString()) {
            throw 'Unexpected provider request.'
        }
        $submitted=$Body | ConvertFrom-Json -AsHashtable
        if ($submitted.properties.OTHER_SETTING -cne 'synthetic-value' -or
            $submitted.properties.PRICE_ROUTE_BE -cne 'primary' -or
            $submitted.properties.ROUTE_CHANGE_REF -cne 'CHG-new') {
            throw 'The settings dictionary was not preserved.'
        }
        if ($env:CASE -eq 'timeout') { throw 'Synthetic timeout with unknown result.' }
        $status=if ($env:CASE -eq 'accepted') {202} else {200}
        $id=if ($env:CASE -eq 'wrong_receipt') {'/wrong'} else {"$appId/config/appsettings"}
        if ($env:CASE -eq 'wrong_route') { $submitted.properties.PRICE_ROUTE_BE='legacy' }
        return @{StatusCode=$status;Content=(@{id=$id;properties=$submitted.properties} |
            ConvertTo-Json -Compress)}
    }
    $failure=$null
    try {
        $receipt=Invoke-OneShotRouteUpdate -ExpectedPrior $prior -Desired $desired `
            -RequestId $requestId
    }
    catch { $failure=$_.Exception.Message }
    if ($env:CASE -eq 'success') {
        if ($failure -or $receipt.httpStatus -ne 200 -or
            $receipt.clientRequestId -cne $requestId.ToString() -or
            ($receipt | ConvertTo-Json -Compress) -match 'synthetic-value') {
            throw "Unexpected successful receipt: $failure"
        }
    } elseif (-not $failure) { throw 'Expected fail-closed route update.' }
    $expected=if ($env:CASE -in @('prior_drift','owner_drift')) {'POST'} else {'POST,PUT'}
    if (($script:methods -join ',') -cne $expected) { throw 'A provider operation was retried.' }
    """
    result = subprocess.run(
        [pwsh, "-NoProfile", "-Command", script],
        env={**os.environ, "SYNC_PATH": str(SYNC), "CASE": case},
        capture_output=True, text=True, timeout=30, check=False,
    )
    assert result.returncode == 0, result.stderr


@pytest.mark.parametrize(
    ("body", "healthy", "valid"),
    [
        (
            '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fix"}',
            False, True,
        ),
        (
            '{"PRICE_ROUTE_BE":"legacy","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fault"}',
            False, True,
        ),
        (
            '{"PRICE_ROUTE_BE":"legacy","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fault"}',
            True, False,
        ),
        (
            '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"legacy","ROUTE_CHANGE_REF":"bad"}',
            False, False,
        ),
        (
            '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_BE":"legacy",'
            '"PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"x"}',
            False, False,
        ),
        (
            '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary",'
            '"ROUTE_CHANGE_REF":"bad value"}',
            False, False,
        ),
        (
            '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"x",'
            '"OTHER":"x"}',
            False, False,
        ),
    ],
)
def test_offline_route_validation(tmp_path, body, healthy, valid):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    file = tmp_path / "routes.json"
    file.write_text(body, encoding="utf-8")
    cmd = [pwsh, "-NoProfile", "-File", str(SYNC), "Validate", "-RoutesPath", str(file)]
    if healthy:
        cmd.append("-Healthy")
    result = subprocess.run(cmd, capture_output=True, check=False, timeout=30)
    assert (result.returncode == 0) is valid


@pytest.mark.parametrize(
    ("transition", "before_be", "before_ref", "after_be", "after_nl", "after_ref", "valid"),
    [
        ("Fault", "primary", "baseline", "legacy", "primary", "CHG-new", True),
        ("Fault", "primary", "CHG-old", "legacy", "primary", "CHG-new", True),
        ("Fault", "primary", "CHG-old", "legacy", "primary", "CHG-old", False),
        ("Fault", "primary", "CHG-old", "legacy", "primary", "baseline", False),
        ("Fault", "legacy", "CHG-old", "legacy", "primary", "CHG-new", False),
        ("Fix", "legacy", "CHG-old", "primary", "primary", "CHG-old", True),
        ("Fix", "legacy", "CHG-old", "primary", "primary", "CHG-other", False),
        ("Fix", "legacy", "baseline", "primary", "primary", "baseline", False),
        ("Fix", "primary", "CHG-old", "primary", "primary", "CHG-old", False),
        ("Fix", "legacy", "CHG-old", "primary", "legacy", "CHG-old", False),
    ],
)
def test_offline_route_transition(
    tmp_path, transition, before_be, before_ref, after_be, after_nl, after_ref, valid,
):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    previous, candidate = tmp_path / "previous.json", tmp_path / "candidate.json"
    previous.write_text(json.dumps({
        "PRICE_ROUTE_BE": before_be, "PRICE_ROUTE_NL": "primary", "ROUTE_CHANGE_REF": before_ref,
    }), encoding="utf-8")
    candidate.write_text(json.dumps({
        "PRICE_ROUTE_BE": after_be, "PRICE_ROUTE_NL": after_nl, "ROUTE_CHANGE_REF": after_ref,
    }), encoding="utf-8")
    result = subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SYNC), "ValidateTransition", "-Transition", transition,
         "-PreviousRoutesPath", str(previous), "-RoutesPath", str(candidate)],
        capture_output=True, check=False, timeout=30,
    )
    assert (result.returncode == 0) is valid


def pr():
    return {
        "number": 7,
        "state": "open",
        "head": {"sha": HEAD, "repo": {"full_name": REPO}},
        "base": {"sha": BASE, "ref": "main", "repo": {"full_name": REPO}},
        "user": {"login": "Copilot", "type": "Bot"},
        "labels": [],
    }


def run_gate(monkeypatch, *, current=None, files=None, body=None, base_body=None, associated=None):
    for key, value in {"REPOSITORY": REPO, "NUMBER": "7", "HEAD": HEAD, "BASE": BASE}.items():
        monkeypatch.setenv(key, value)
    current = pr() if current is None else current
    files = [{"filename": ROUTE, "status": "modified"}] if files is None else files
    associated = [[current]] if associated is None else associated
    body = body or (
        b'{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fix"}'
    )
    base_body = base_body or (
        b'{"PRICE_ROUTE_BE":"legacy","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fix"}'
    )
    calls = []

    def api(args, timeout):
        calls.append(args)
        path = args[-1]
        if "/commits/" in path:
            return json.dumps(associated).encode()
        if "/pulls/" in path:
            return json.dumps(current).encode()
        if "/compare/" in path:
            return json.dumps({"files": files}).encode()
        if "/contents/" in path:
            return base_body if path.endswith(f"?ref={BASE}") else body
        raise AssertionError(path)

    monkeypatch.setattr(subprocess, "check_output", api)
    exec(compile(python_blocks("test")[0], "<gate>", "exec"), {})
    return calls


def test_gate_accepts_exact_healthy_head(monkeypatch):
    calls = run_gate(monkeypatch)
    assert len(calls) == 5 and f"?ref={HEAD}" in calls[-1][-1]


@pytest.mark.parametrize(
    "case", ["fork", "closed", "stale", "unlabelled", "multiple", "other", "truncated",
             "legacy", "healthy_base", "wrong_reference", "baseline_reference"]
)
def test_gate_rejects_ineligible_changes(monkeypatch, case):
    current = pr()
    files = [{"filename": ROUTE, "status": "modified"}]
    associated = [[pr()]]
    body = None
    base_body = None
    if case == "fork":
        current["head"]["repo"]["full_name"] = "fork/repo"
    elif case == "closed":
        current["state"] = "closed"
    elif case == "stale":
        current["head"]["sha"] = "c" * 40
    elif case == "unlabelled":
        current["user"] = {"login": "presenter", "type": "User"}
    elif case == "multiple":
        associated = [[pr()], [pr()]]
    elif case == "other":
        files.append({"filename": "other", "status": "modified"})
    elif case == "truncated":
        files *= 300
    elif case == "legacy":
        body = b'{"PRICE_ROUTE_BE":"legacy","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fault"}'
    elif case == "healthy_base":
        base_body = (
            b'{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fix"}'
        )
    elif case == "wrong_reference":
        body = b'{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"other"}'
    elif case == "baseline_reference":
        base_body = (
            b'{"PRICE_ROUTE_BE":"legacy","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"baseline"}'
        )
        body = (
            b'{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"baseline"}'
        )
    with pytest.raises(SystemExit):
        run_gate(monkeypatch, current=current, files=files, body=body,
                 base_body=base_body, associated=associated)


def test_copied_destructive_helpers_cannot_target_original_retailx():
    for name in (
        "Invoke-CheckoutDemoRepo.ps1", "Invoke-CopilotCloudAgent.ps1",
    ):
        source = (SCENARIO / "scripts" / name).read_text(encoding="utf-8")
        assert "throw " in source
        for forbidden in ("demo/checkout", "checkout-demo-reset", "rg-retailtx-", "gh api"):
            assert forbidden not in source


@pytest.mark.parametrize(
    "name",
    ["Invoke-CheckoutDemoRepo.ps1", "Invoke-CopilotCloudAgent.ps1"],
)
def test_obsolete_helpers_reject_reset_without_mutation(name):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    result = subprocess.run(
        [pwsh, "-NoProfile", "-File", str(SCENARIO / "scripts" / name), "Reset"],
        capture_output=True, text=True, timeout=20, check=False,
    )
    assert result.returncode != 0
    assert any(message in result.stderr for message in (
        "No branch, tag, issue or PR reset is supported",
        "No Copilot Azure identity is provisioned or required",
    ))


def test_obsolete_original_checkout_code_loop_removed():
    assert not (SCENARIO / "tests" / "Test-CheckoutCodeLoop.ps1").exists()


def test_route_sync_requires_ownership_before_write():
    source = SYNC.read_text(encoding="utf-8")
    assert "rg-retailxgh-checkout-$EnvironmentName-$Location" in source
    for expected in ("retailx-github-copilot", "invoke-retailxgh-checkout", "ownerToken",
                     "ExpectedAppId", "checkout-web", "app-rxgh-checkout-$EnvironmentName-"):
        assert expected in source
    assert "Assert-ScenarioTarget\n        $response = Invoke-WebRequest" in source
    assert 'Invoke-WebRequest @request -Method PUT' in source


@pytest.mark.parametrize("mode", ["valid", "wrong_owner", "wrong_app", "wrong_identity"])
def test_target_assertion_against_mocked_azure(mode):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    script = r"""
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile(
      $env:SYNC_PATH, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw 'Syntax error.' }
    $definition = $ast.FindAll({
      param($node)
      $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -ceq 'Assert-ScenarioTarget'
    }, $true)
    . ([scriptblock]::Create($definition[0].Extent.Text))
    $SubscriptionId = [guid]'11111111-1111-1111-1111-111111111111'
    $Action = 'Apply'
    $TenantId = [guid]'22222222-2222-2222-2222-222222222222'
    $ClientId = [guid]'33333333-3333-3333-3333-333333333333'
    $EnvironmentName = 'demo1'
    $OwnerToken = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    $ResourceGroup = 'rg-retailxgh-checkout-demo1-westeurope'
    $WebAppName = 'app-rxgh-checkout-demo1-abcdef'
    $appId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup" +
      "/providers/Microsoft.Web/sites/$WebAppName"
    function Invoke-RetailAzure {
      param([guid]$SubscriptionId, [string[]]$Arguments)
      $tags = @{ demo='retailx-github-copilot'; managedBy='invoke-retailxgh-checkout'
                 environmentId=$EnvironmentName; ownerToken=$OwnerToken; component='checkout-web' }
      if ($env:CASE -eq 'wrong_owner') { $tags.ownerToken = 'wrong' }
      switch ("$($Arguments[0]) $($Arguments[1])") {
        'account show' {
          $client = if ($env:CASE -eq 'wrong_identity') { [guid]::Empty } else { $ClientId }
          return @{ id=$SubscriptionId.ToString(); tenantId=$TenantId.ToString()
                    user=@{name=$client.ToString()} }
        }
        'group show' { return @{ name=$ResourceGroup; tags=$tags } }
        'webapp show' {
          $id = if ($env:CASE -eq 'wrong_app') { "$appId-other" } else { $appId }
          return @{ id=$id; tags=$tags }
        }
        default { throw 'Unexpected operation; no Azure call allowed.' }
      }
    }
    Assert-ScenarioTarget
    """
    env = {**os.environ, "SYNC_PATH": str(SYNC), "CASE": mode}
    result = subprocess.run(
        [pwsh, "-NoProfile", "-Command", script], env=env, capture_output=True,
        check=False, timeout=30,
    )
    assert (result.returncode == 0) is (mode == "valid"), result.stderr.decode(errors="replace")


def execute_isolated_test(monkeypatch, tmp_path, failure=None):
    env = {
        "REPOSITORY": REPO, "HEAD": HEAD, "TRUSTED_SHA": BASE,
        "SOURCE_RUN": "21", "SOURCE_ATTEMPT": "1", "GITHUB_RUN_ATTEMPT": "1",
        "GITHUB_RUN_ID": "50", "RECONCILED_THROUGH": "",
        "AZURE_SUBSCRIPTION_ID": "11111111-1111-1111-1111-111111111111",
        "AZURE_TENANT_ID": "22222222-2222-2222-2222-222222222222",
        "AZURE_CLIENT_ID": "33333333-3333-3333-3333-333333333333",
        "RESOURCE_GROUP": "test-group", "WEBAPP_NAME": "test-app",
        "APP_ID": "/subscriptions/11111111-1111-1111-1111-111111111111/"
                  "resourceGroups/test-group/providers/Microsoft.Web/sites/test-app",
        "ENVIRONMENT_NAME": "test", "LOCATION": "west", "OWNER_TOKEN": "owner",
        "RUNNER_TEMP": str(tmp_path), "GITHUB_OUTPUT": str(tmp_path / "output"),
        "GITHUB_STEP_SUMMARY": str(tmp_path / "summary"),
    }
    if failure == "bad_target":
        env["APP_ID"] = "/subscriptions/foreign"
    for key, value in env.items():
        monkeypatch.setenv(key, value)
    calls = []
    reads = []
    selected = pr()

    def check_output(args, timeout):
        assert timeout > 0
        if args[0] == "git":
            return BASE.encode()
        if args[0] == "az":
            return b"test-app.azurewebsites.net"
        assert args[0] == "gh"
        path = args[-1]
        if "/actions/runs/" in path:
            conclusion = "skipped" if failure == "skipped_gate" else "success"
            result = [{"jobs": [{"name": "retailx-copilot-test-gate", "conclusion": conclusion}]}]
        elif "/actions/workflows/" in path:
            runs = [] if failure != "unreconciled" else [{
                "id": 40, "status": "completed", "conclusion": "failure",
                "updated_at": "2026-01-01T00:00:00Z",
            }]
            result = [{"total_count": len(runs), "workflow_runs": runs}]
        elif "/git/ref/heads/main" in path:
            reads.append(1)
            sha = "c" * 40 if failure == "stale_evidence" and len(reads) > 2 else BASE
            result = {"object": {"sha": sha}}
        elif "/commits/" in path:
            result = [[selected]]
        elif "/pulls/" in path:
            result = selected
        elif "/compare/" in path:
            files = [{"filename": ROUTE, "status": "modified"}]
            if failure == "extra_file":
                files.append({"filename": "other", "status": "modified"})
            result = {"files": files}
        elif "/contents/" in path:
            return (
                b'{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fix"}'
            )
        else:
            raise AssertionError(path)
        return json.dumps(result).encode()

    def run(args, **kwargs):
        calls.append(args)
        if failure == "update_timeout" and "Apply" in args:
            raise subprocess.TimeoutExpired(args, kwargs["timeout"])
        return subprocess.CompletedProcess(args, 0)

    class Response:
        status = 200

        def __init__(self, value):
            self.value = value

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def read(self, size):
            return json.dumps(self.value).encode()

    class Opener:
        def open(self, request, timeout):
            if request.full_url.endswith("/health"):
                return Response({"status": "ok", "routes": {"BE": "primary", "NL": "primary"}})
            body = json.loads(request.data)
            return Response({
                "country": body["country"], "priceRoute": "primary",
                "priceLookupMs": 1500 if failure == "slow" else 25,
                "store": body["store"], "currency": "EUR", "transactionId": str(uuid.uuid4()),
            })

    monkeypatch.setattr(subprocess, "check_output", check_output)
    monkeypatch.setattr(subprocess, "run", run)
    monkeypatch.setattr(urllib.request, "build_opener", lambda *args: Opener())
    return calls, lambda: exec(compile(python_blocks("test-deploy")[1], "<test>", "exec"), {})


def test_isolated_rollout_produces_exact_head_evidence(monkeypatch, tmp_path):
    calls, execute = execute_isolated_test(monkeypatch, tmp_path)
    execute()
    assert sum("Apply" in call for call in calls) == 1
    assert (tmp_path / "output").read_text(encoding="utf-8") == f"pr=7\nhead={HEAD}\n"
    assert "Fresh price lookup milliseconds" in (tmp_path / "summary").read_text(encoding="utf-8")


@pytest.mark.parametrize("conclusion", ["success", "skipped", "failure"])
def test_begin_creates_pending_check_only_for_successful_gate(monkeypatch, tmp_path, conclusion):
    env = {
        "REPOSITORY": REPO, "HEAD": HEAD, "TRUSTED_SHA": BASE,
        "SOURCE_RUN": "21", "SOURCE_ATTEMPT": "1",
        "RUN_URL": "https://github.com/example/repo/actions/runs/50",
        "GITHUB_OUTPUT": str(tmp_path / "output"),
    }
    for key, value in env.items():
        monkeypatch.setenv(key, value)
    calls = []

    def api(args, timeout):
        calls.append(args)
        if "--method" in args:
            return b'{"id":123}'
        path = args[-1]
        if "/actions/runs/" in path:
            return json.dumps([{"jobs": [
                {"name": "retailx-copilot-test-gate", "conclusion": conclusion}
            ]}]).encode()
        if "/commits/" in path:
            return json.dumps([[pr()]]).encode()
        if "/pulls/" in path:
            return json.dumps(pr()).encode()
        raise AssertionError(path)

    monkeypatch.setattr(subprocess, "check_output", api)
    monkeypatch.setattr(subprocess, "run", lambda args, **kwargs: calls.append(args))
    script = compile(python_blocks("test-deploy")[0], "<begin>", "exec")
    if conclusion in ("skipped", "failure"):
        with pytest.raises(SystemExit) as stopped:
            exec(script, {})
        assert stopped.value.code == 0
        if conclusion == "skipped":
            assert not any("--method" in call for call in calls)
        else:
            assert any("conclusion=failure" in call for call in calls)
    else:
        exec(script, {})
        assert "check=123" in (tmp_path / "output").read_text(encoding="utf-8")
        assert any("status=in_progress" in call for call in calls)


@pytest.mark.parametrize(
    ("result", "stale", "expected"),
    [("success", "", "success"), ("failure", "", "failure"),
     ("success", "head", "failure"), ("success", "base", "failure"),
     ("success", "main", "failure")],
)
def test_report_finishes_check_without_stale_success(monkeypatch, result, stale, expected):
    env = {
        "REPOSITORY": REPO, "HEAD": HEAD, "NUMBER": "7", "CHECK": "123", "TRUSTED_SHA": BASE,
        "RESULT": result, "RUN_URL": "https://github.com/example/repo/actions/runs/50",
    }
    for key, value in env.items():
        monkeypatch.setenv(key, value)
    current = pr()
    if stale == "head":
        current["head"]["sha"] = "c" * 40
    elif stale == "base":
        current["base"]["sha"] = "c" * 40
    calls = []

    def api(args, **kwargs):
        main_sha = "c" * 40 if stale == "main" else BASE
        response = {"object": {"sha": main_sha}} if "/git/ref/" in args[-1] else current
        return json.dumps(response).encode()

    monkeypatch.setattr(subprocess, "check_output", api)
    monkeypatch.setattr(subprocess, "run", lambda args, **kwargs: calls.append(args))
    exec(compile(python_blocks("test-deploy")[2], "<report>", "exec"), {})
    assert len(calls) == 1
    assert "PATCH" in calls[0] and f"conclusion={expected}" in calls[0]


@pytest.mark.parametrize("failure", ["skipped_gate", "extra_file", "unreconciled", "bad_target"])
def test_isolated_rollout_rejects_before_apply(monkeypatch, tmp_path, failure):
    calls, execute = execute_isolated_test(monkeypatch, tmp_path, failure)
    with pytest.raises(SystemExit):
        execute()
    assert not any("Apply" in call for call in calls)
    assert not (tmp_path / "summary").exists()


@pytest.mark.parametrize("failure", ["slow", "stale_evidence"])
def test_isolated_rollout_never_reports_stale_or_slow_evidence(monkeypatch, tmp_path, failure):
    calls, execute = execute_isolated_test(monkeypatch, tmp_path, failure)
    with pytest.raises(SystemExit):
        execute()
    assert sum("Apply" in call for call in calls) == 1
    assert not (tmp_path / "output").exists()
    assert not (tmp_path / "summary").exists()


def test_unknown_update_is_not_replayed_in_run(monkeypatch, tmp_path):
    calls, execute = execute_isolated_test(monkeypatch, tmp_path, "update_timeout")
    with pytest.raises(subprocess.TimeoutExpired):
        execute()
    assert sum("Apply" in call for call in calls) == 1
    assert not (tmp_path / "summary").exists()


def execute_release(monkeypatch, tmp_path, failure=None, *, repair=False):
    subscription = "11111111-1111-1111-1111-111111111111"
    env = {
        "REPOSITORY": REPO, "HEAD": BASE, "BEFORE": "c" * 40, "GITHUB_RUN_ATTEMPT": "1",
        "GITHUB_RUN_ID": "50", "RECONCILED_THROUGH": "",
        "GITHUB_SERVER_URL": "https://github.com",
        "AZURE_SUBSCRIPTION_ID": subscription, "RESOURCE_GROUP": "prod-group",
        "AZURE_TENANT_ID": "22222222-2222-2222-2222-222222222222",
        "AZURE_CLIENT_ID": "33333333-3333-3333-3333-333333333333",
        "WEBAPP_NAME": "prod-app",
        "APP_ID": f"/subscriptions/{subscription}/resourceGroups/prod-group/"
                  "providers/Microsoft.Web/sites/prod-app",
        "ENVIRONMENT_NAME": "prod", "LOCATION": "west", "OWNER_TOKEN": "owner",
        "GITHUB_STEP_SUMMARY": str(tmp_path / "summary"),
    }
    if failure == "bad_target":
        env["APP_ID"] = "/subscriptions/foreign"
    for key, value in env.items():
        monkeypatch.setenv(key, value)
    declared = {"PRICE_ROUTE_BE": "primary" if repair else "legacy", "PRICE_ROUTE_NL": "primary",
                "ROUTE_CHANGE_REF": "fix" if repair else "fault"}
    merged = pr()
    merged.update(merged=True, merged_at="2026-01-01T00:00:00Z", merge_commit_sha=BASE,
                  merged_by={"type": "Bot" if failure == "bot_merge" else "User"})
    merged["user"] = {"login": "Copilot" if repair else "human",
                      "type": "Bot" if repair else "User", "id": 1}
    if failure in ("presenter_reset", "human_no_test"):
        merged["user"] = {"login": "human", "type": "User", "id": 1}
    if failure == "presenter_reset":
        merged["labels"] = [{"name": "retailx-copilot-presenter-reset"}]
    calls = []

    def check_output(args, timeout):
        assert timeout > 0
        if args[0] == "git":
            return BASE.encode()
        if args[0] == "az":
            return b"prod-app.azurewebsites.net"
        assert args[0] == "gh"
        path = args[-1]
        if "/git/ref/heads/main" in path:
            result = {"object": {"sha": BASE}}
        elif "/actions/workflows/" in path:
            runs = [] if failure != "unreconciled" else [{
                "id": 40, "status": "completed", "conclusion": "failure",
                "updated_at": "2026-01-01T00:00:00Z",
            }]
            result = [{"total_count": len(runs), "workflow_runs": runs}]
        elif "/commits/" in path and path.endswith("/pulls"):
            result = [[merged]]
        elif "/compare/" in path:
            result = {"files": [{"filename": ROUTE, "status": "modified"}]}
        elif path.endswith("/pulls/7"):
            result = merged
        elif path.endswith("/pulls/7/files"):
            result = [[{"filename": ROUTE, "status": "modified"}]]
        elif path.endswith("/pulls/7/reviews"):
            result = [[{"state": "COMMENTED" if failure == "no_review" else "APPROVED",
                        "commit_id": HEAD, "user": {"type": "User", "id": 2},
                        "submitted_at": ("2026-01-02T00:00:00Z" if failure == "review_after_merge"
                                         else "2025-12-31T23:59:59Z")}]]
        elif "/git/commits/" in path:
            result = {"parents": [{"sha": "c" * 40}]}
        elif "/contents/" in path:
            previous = {"PRICE_ROUTE_BE": "legacy" if repair else "primary",
                        "PRICE_ROUTE_NL": "primary", "ROUTE_CHANGE_REF": "previous"}
            return json.dumps(previous).encode()
        elif "/check-runs?" in path:
            check = {"name": "retailx-copilot-demo-head-test", "id": 5, "head_sha": HEAD,
                     "app": {"slug": "github-actions"}, "status": "completed",
                     "conclusion": "success", "completed_at": "2025-12-31T23:59:59Z",
                     "external_id": "d" * 40 if failure == "changed_base" else "c" * 40,
                     "details_url": "https://github.com/example/repo/actions/runs/99"}
            result = [{"check_runs": [] if failure in (
                "no_test", "human_no_test", "presenter_reset"
            ) else [check]}]
        elif path.endswith("/actions/runs/99"):
            result = {"name": "Retailx GitHub Copilot pre-merge demo test",
                      "path": ".github/workflows/retailx-github-copilot-test-deploy.yml",
                      "event": "workflow_run", "status": "completed", "conclusion": "success",
                      "repository": {"full_name": REPO}}
        else:
            raise AssertionError(path)
        return json.dumps(result).encode()

    def run(args, **kwargs):
        calls.append(args)
        return subprocess.CompletedProcess(args, 0)

    class Response:
        status = 200

        def __init__(self, value):
            self.value = value

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def read(self, size):
            return json.dumps(self.value).encode()

    class Opener:
        def open(self, request, timeout):
            if request.full_url.endswith("/health"):
                return Response({"status": "ok",
                                 "routes": {"BE": declared["PRICE_ROUTE_BE"], "NL": "primary"}})
            body = json.loads(request.data)
            selected = declared[f"PRICE_ROUTE_{body['country']}"]
            return Response({
                "country": body["country"], "store": body["store"], "currency": "EUR",
                "priceRoute": selected, "priceLookupMs": 1500 if selected == "legacy" else 25,
                "transactionId": str(uuid.uuid4()),
            })

    original_open = builtins.open

    def open_file(path, *args, **kwargs):
        if path == ROUTE:
            return io.StringIO(json.dumps(declared))
        return original_open(path, *args, **kwargs)

    monkeypatch.setattr(subprocess, "check_output", check_output)
    monkeypatch.setattr(subprocess, "run", run)
    monkeypatch.setattr(urllib.request, "build_opener", lambda *args: Opener())
    monkeypatch.setattr(builtins, "open", open_file)
    return calls, lambda: exec(compile(python_blocks("release")[0], "<release>", "exec"), {})


def test_reviewed_fault_is_deployed_from_main_with_live_proof(monkeypatch, tmp_path):
    calls, execute = execute_release(monkeypatch, tmp_path)
    execute()
    assert sum("Apply" in call for call in calls) == 1
    assert any("name=retailx-copilot-demo-route-proof" in call for call in calls)
    proof_call = next(
        call for call in calls if "name=retailx-copilot-demo-route-proof" in call
    )
    app_id = (
        "/subscriptions/11111111-1111-1111-1111-111111111111/resourcegroups/prod-group/"
        "providers/microsoft.web/sites/prod-app"
    )
    binding = "\n".join(("retailx-demo-route-proof-v1", REPO, BASE, app_id, "owner",
                         "legacy", "primary", "fault"))
    assert f"external_id={hashlib.sha256(binding.encode()).hexdigest()}" in proof_call
    summary = (tmp_path / "summary").read_text(encoding="utf-8")
    assert BASE in summary and "legacy" in summary and "fault" in summary


@pytest.mark.parametrize(
    "failure", [
        "bad_target", "bot_merge", "no_review", "review_after_merge", "no_test", "human_no_test",
        "changed_base", "unreconciled",
    ]
)
def test_release_fails_closed_before_mutation(monkeypatch, tmp_path, failure):
    calls, execute = execute_release(
        monkeypatch, tmp_path, failure,
        repair=failure in ("no_test", "human_no_test", "changed_base"),
    )
    with pytest.raises(SystemExit):
        execute()
    assert not any("Apply" in call for call in calls)
    assert not (tmp_path / "summary").exists()


def test_repair_release_requires_prior_isolated_check(monkeypatch, tmp_path):
    calls, execute = execute_release(monkeypatch, tmp_path, repair=True)
    execute()
    assert sum("Apply" in call for call in calls) == 1


def test_presenter_reset_cannot_bypass_exact_head_evidence(monkeypatch, tmp_path):
    calls, execute = execute_release(monkeypatch, tmp_path, "presenter_reset", repair=True)
    with pytest.raises(SystemExit):
        execute()
    assert not any("Apply" in call for call in calls)


@pytest.mark.parametrize(
    "case", ["valid", "wrong_hash", "expired", "failed_run", "wrong_main", "wrong_content",
             "wrong_live", "incomplete_history"],
)
def test_production_proof_admission_offline(case):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    script = r"""
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile(
        $env:SYNC_PATH, [ref]$tokens, [ref]$errors)
    foreach ($name in @('ConvertFrom-DeclaredRoute', 'Assert-DemoRouteProvenance')) {
        $node = $ast.FindAll({ param($x)
            $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $x.Name -ceq $name }, $true)
        . ([scriptblock]::Create($node[0].Extent.Text))
    }
    $Repository = 'example/repo'
    $CommitSha = 'b' * 40
    $appId = '/subscriptions/11111111-1111-1111-1111-111111111111' +
        '/resourceGroups/prod/providers/Microsoft.Web/sites/app'
    $OwnerToken = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    $keys = @('PRICE_ROUTE_BE','PRICE_ROUTE_NL','ROUTE_CHANGE_REF')
    $declared = @{ PRICE_ROUTE_BE='legacy'; PRICE_ROUTE_NL='primary'; ROUTE_CHANGE_REF='fault' }
    $Healthy = $false
    $drift = @()
    $MaxAgeMinutes = 120
    $binding = @('retailx-demo-route-proof-v1', $Repository, $CommitSha, $appId.ToLowerInvariant(),
        $OwnerToken, 'legacy', 'primary', 'fault') -join "`n"
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes($binding))).ToLowerInvariant()
    if ($env:CASE -eq 'wrong_hash') { $hash = 'c' * 64 }
    $date = if ($env:CASE -eq 'expired') { [DateTimeOffset]::UtcNow.AddHours(-3) } `
        else { [DateTimeOffset]::UtcNow.AddSeconds(-5) }
    $check = @{ id=4; name='retailx-copilot-demo-route-proof'; app=@{slug='github-actions'}
        status='completed'; conclusion='success'; head_sha=$CommitSha; external_id=$hash
        details_url='https://github.com/example/repo/actions/runs/50'
        completed_at=$date.ToString('o') }
    function Invoke-GitHubJson {
        param([string]$Path, [switch]$Paginate)
        if ($Path -eq 'git/ref/heads/main') {
            $sha = if ($env:CASE -eq 'wrong_main') { 'c' * 40 } else { $CommitSha }
            return @{object=@{sha=$sha}}
        }
        if ($Path -like 'contents/*') {
            $text = if ($env:CASE -eq 'wrong_content') {
                '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fault"}'
            } else {
                '{"PRICE_ROUTE_BE":"legacy","PRICE_ROUTE_NL":"primary","ROUTE_CHANGE_REF":"fault"}'
            }
            return @{encoding='base64'; size=$text.Length
                content=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($text))}
        }
        if ($Path -like 'commits/*') {
            $count = if ($env:CASE -eq 'incomplete_history') { 2 } else { 1 }
            return @(@{total_count=$count; check_runs=@($check)})
        }
        if ($Path -eq 'actions/runs/50') {
            $conclusion = if ($env:CASE -eq 'failed_run') { 'failure' } else { 'success' }
            return @{path='.github/workflows/retailx-github-copilot-release.yml@refs/heads/main'
                event='push'; head_branch='main'; head_sha=$CommitSha; run_attempt=1
                status='completed'; conclusion=$conclusion; repository=@{full_name=$Repository}}
        }
        throw 'Unexpected GitHub read.'
    }
    function Assert-ProvenanceLifecycle { }
    function Assert-ScenarioTarget { }
    function Get-LiveRoute {
        if ($env:CASE -eq 'wrong_live') {
            return @{PRICE_ROUTE_BE='primary';PRICE_ROUTE_NL='primary';ROUTE_CHANGE_REF='fault'}
        }
        return $declared
    }
    $proof = Assert-DemoRouteProvenance
    if (-not $proof.verified -or $proof.commit -cne $CommitSha) { throw 'Missing verified proof.' }
    """
    result = subprocess.run(
        [pwsh, "-NoProfile", "-Command", script],
        env={**os.environ, "SYNC_PATH": str(SYNC), "CASE": case},
        capture_output=True, text=True, timeout=30, check=False,
    )
    assert (result.returncode == 0) is (case == "valid"), result.stderr


@pytest.mark.parametrize(
    "case", ["valid", "timeout_observed", "wrong_federation", "wrong_scope", "extra_permission"],
)
def test_identity_journal_and_scoped_grants_offline(tmp_path, case):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    script = r"""
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile(
        $env:IDENTITY_PATH, [ref]$tokens, [ref]$errors)
    foreach ($name in @('Get-ExactIdentity','Test-Role','Test-ObservedStep',
        'Complete-ObservedStep','Submit-IdentityStep','Get-PendingIdentityObservation')) {
        $node = $ast.FindAll({ param($x)
            $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $x.Name -ceq $name }, $true)
        . ([scriptblock]::Create($node[0].Extent.Text))
    }
    $Stage='test'; $issuer='https://token.actions.githubusercontent.com'; $audience='api://AzureADTokenExchange'
    $subject='repo:example/repo:environment:retailx-copilot-test'
    $webActions=@('Microsoft.Web/sites/read','Microsoft.Web/sites/config/read',
        'Microsoft.Web/sites/config/write','Microsoft.Web/sites/config/list/action')
    $groupActions=@('Microsoft.Resources/subscriptions/resourceGroups/read')
    $steps=@('identity','federation','webRole','groupRole','webGrant','groupGrant')
    $journalPath=$env:JOURNAL
    $journal=@{ groupName='owned'; groupId='/subscriptions/sub/resourceGroups/owned'
        appId='/subscriptions/sub/resourceGroups/owned/providers/Microsoft.Web/sites/app'
        identityName='id-rxgh-test-12345678901234567890123456789012'; location='west'
        ownerToken='owner'; clientId=$null; principalId=$null; completed=@(); pending=$null
        webRoleId='11111111-1111-1111-1111-111111111111'
        groupRoleId='22222222-2222-2222-2222-222222222222'
        webGrantId='33333333-3333-3333-3333-333333333333'
        groupGrantId='44444444-4444-4444-4444-444444444444' }
    $script:cloud=@{ identity=$null; federation=$null; roles=@{}; grants=@(); writes=@() }
    function Get-RoleResource {
        param([hashtable]$Journal, [string]$Id)
        if ($script:cloud.roles.ContainsKey($Id)) { return $script:cloud.roles[$Id] }
        return $null
    }
    function Save-RetailState {
        param([hashtable]$State, [string]$Path)
        [IO.File]::WriteAllText($Path, ($State | ConvertTo-Json -Depth 20))
    }
    function Invoke-Az {
        param([string[]]$Arguments)
        $operation="$($Arguments[0]) $($Arguments[1])"
        if ($Arguments[0] -eq 'identity' -and $Arguments[1] -eq 'federated-credential') {
            $operation += " $($Arguments[2])"
        } elseif ($Arguments[0] -eq 'role') { $operation += " $($Arguments[2])" }
        switch ($operation) {
            'identity list' {
                if ($script:cloud.identity) { return $script:cloud.identity }; return
            }
            'identity create' {
                if (-not (Test-Path $journalPath) -or
                    (Get-Content $journalPath -Raw | ConvertFrom-Json).pending -cne 'identity') {
                    throw 'Write was not journalled first.'
                }
                $script:cloud.writes += 'identity'
                $script:cloud.identity=@{name=$journal.identityName
                    id="$($journal.groupId)/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$($journal.identityName)"
                    clientId='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
                    principalId='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
                    tags=@{demo='retailx-github-copilot'; managedBy='retailxgh-github-identity'
                        ownerToken=$journal.ownerToken; stage=$Stage}}
                if ($env:CASE -eq 'timeout_observed') { throw 'Synthetic unknown write outcome.' }
                return $script:cloud.identity
            }
            'identity federated-credential list' {
                if ($script:cloud.federation) { return $script:cloud.federation }; return
            }
            'identity federated-credential create' {
                $script:cloud.writes += 'federation'
                $script:cloud.federation=@{name='github-environment';issuer=$issuer;subject=$subject;audiences=@($audience)}
                return $script:cloud.federation
            }
            'role definition list' {
                $id=$Arguments[[Array]::IndexOf($Arguments,'--name')+1]
                if ($script:cloud.roles.ContainsKey($id)) { return $script:cloud.roles[$id] }
                return
            }
            'rest --method' {
                $definition=$Arguments[[Array]::IndexOf($Arguments,'--body')+1] |
                    ConvertFrom-Json -AsHashtable
                $uri=$Arguments[[Array]::IndexOf($Arguments,'--uri')+1]
                if ($uri -cnotmatch '/roleDefinitions/([0-9a-f-]{36})\?') {
                    throw 'Unexpected role URI.'
                }
                $id=$Matches[1]
                $script:cloud.writes += 'role'
                $script:cloud.roles[$id]=@{name=$id
                    id="$($journal.groupId)/providers/Microsoft.Authorization/roleDefinitions/$id"
                    properties=$definition.properties}
                return $script:cloud.roles[$id]
            }
            'role assignment list' { return $script:cloud.grants }
            'role assignment create' {
                $id=$Arguments[[Array]::IndexOf($Arguments,'--name')+1]
                $role=$Arguments[[Array]::IndexOf($Arguments,'--role')+1]
                $scope=$Arguments[[Array]::IndexOf($Arguments,'--scope')+1]
                $script:cloud.writes += 'grant'
                $grant=@{name=$id; scope=$scope; principalId=$journal.principalId
                    roleDefinitionId="/subscriptions/sub/providers/Microsoft.Authorization/roleDefinitions/$role"}
                $script:cloud.grants += $grant
                return $grant
            }
            default { throw "Unexpected mocked operation $operation" }
        }
    }
    if ($env:CASE -eq 'timeout_observed') {
        try { Submit-IdentityStep $journal 'identity'; throw 'Expected timeout.' } catch {
            if ($_.Exception.Message -cne 'Synthetic unknown write outcome.') { throw }
        }
        if ($journal.pending -cne 'identity' -or $journal.completed.Count -ne 0) {
            throw 'Pending state lost.'
        }
        $observation=Get-PendingIdentityObservation $journal
        if ($observation.status -cne 'Blocked' -or -not $observation.resourceVisible -or
            $observation.stateChanged -or $journal.pending -cne 'identity' -or
            $journal.clientId -or $script:cloud.writes.Count -ne 1) {
            throw 'Observation changed or replayed an unknown identity operation.'
        }
        exit 0
    } else { Submit-IdentityStep $journal 'identity' }
    foreach ($step in @('federation','webRole','groupRole','webGrant','groupGrant')) {
        Submit-IdentityStep $journal $step
    }
    if ($journal.pending -or $journal.completed.Count -ne 6 -or $script:cloud.writes.Count -ne 6) {
        throw 'Identity operations were replayed or not journalled.'
    }
    if ($env:CASE -eq 'wrong_federation') {
        $script:cloud.federation.subject='repo:other/repo:environment:prod'
    }
    if ($env:CASE -eq 'wrong_scope') { $script:cloud.grants[0].scope=$journal.groupId }
    if ($env:CASE -eq 'extra_permission') {
        $script:cloud.roles[$journal.webRoleId].properties.permissions[0].actions +=
            'Microsoft.Web/sites/delete'
    }
    foreach ($step in $steps) {
        if (-not (Test-ObservedStep $journal $step)) { throw 'Missing operation.' }
    }
    """
    result = subprocess.run(
        [pwsh, "-NoProfile", "-Command", script],
        env={**os.environ,
             "IDENTITY_PATH": str(SCENARIO / "scripts" / "Invoke-CheckoutDeployIdentity.ps1"),
             "JOURNAL": str(tmp_path / "journal.json"), "CASE": case},
        capture_output=True, text=True, timeout=90, check=False,
    )
    assert (result.returncode == 0) is (case in ("valid", "timeout_observed")), result.stderr


@pytest.mark.parametrize(
    "case", ["success", "timeout_observed", "unknown_still_visible", "foreign_assignment",
             "wrong_owner", "role_drift", "extra_federation", "missing_recorded", "reappeared",
             "read_error"],
)
def test_identity_removal_is_ordered_journaled_and_fail_closed(tmp_path, case):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    script = r"""
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    $tokens=$null; $errors=$null
    $ast=[System.Management.Automation.Language.Parser]::ParseFile(
        $env:IDENTITY_PATH,[ref]$tokens,[ref]$errors)
    foreach ($name in @('Get-ExactIdentity','Test-Role','Test-ObservedStep',
        'Assert-CleanupSnapshot','Complete-ObservedRemoval','Submit-IdentityRemoval',
        'Get-PendingIdentityObservation')) {
        $node=$ast.FindAll({param($x)
            $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $x.Name -ceq $name},$true)
        . ([scriptblock]::Create($node[0].Extent.Text))
    }
    $Stage='test'; $issuer='https://token.actions.githubusercontent.com'
    $audience='api://AzureADTokenExchange'
    $subject='repo:example/repo:environment:retailx-copilot-test'
    $webActions=@('Microsoft.Web/sites/read','Microsoft.Web/sites/config/read',
        'Microsoft.Web/sites/config/write','Microsoft.Web/sites/config/list/action')
    $groupActions=@('Microsoft.Resources/subscriptions/resourceGroups/read')
    $journalPath=$env:JOURNAL
    $steps=@('identity','federation','webRole','groupRole','webGrant','groupGrant')
    $journal=@{groupName='owned';groupId='/subscriptions/sub/resourceGroups/owned'
        appId='/subscriptions/sub/resourceGroups/owned/providers/Microsoft.Web/sites/app'
        identityName='id-rxgh-test-12345678901234567890123456789012';ownerToken='owner'
        clientId='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
        principalId='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
        webRoleId='11111111-1111-1111-1111-111111111111'
        groupRoleId='22222222-2222-2222-2222-222222222222'
        webGrantId='33333333-3333-3333-3333-333333333333'
        groupGrantId='44444444-4444-4444-4444-444444444444'
        completed=$steps;removed=@();pending=$null;removalStarted=$true}
    $script:cloud=@{identity=@{name=$journal.identityName
        id="$($journal.groupId)/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$($journal.identityName)"
        clientId=$journal.clientId;principalId=$journal.principalId
        tags=@{demo='retailx-github-copilot';managedBy='retailxgh-github-identity'
            ownerToken='owner';stage=$Stage}}
        federation=@(@{name='github-environment';issuer=$issuer;subject=$subject
            audiences=@($audience)})
        roles=@{};grants=@();writes=@()}
    foreach ($step in @('webRole','groupRole')) {
        $id=if ($step -eq 'webRole') {$journal.webRoleId} else {$journal.groupRoleId}
        $actions=if ($step -eq 'webRole') {$webActions} else {$groupActions}
        $script:cloud.roles[$id]=@{name=$id
            id="$($journal.groupId)/providers/Microsoft.Authorization/roleDefinitions/$id"
            properties=@{type='CustomRole';roleName="retailxgh-$Stage-$step-$id"
                assignableScopes=@($journal.groupId)
                permissions=@(@{actions=$actions;notActions=@();dataActions=@();notDataActions=@()})}}
    }
    foreach ($step in @('webGrant','groupGrant')) {
        $id=if ($step -eq 'webGrant') {$journal.webGrantId} else {$journal.groupGrantId}
        $role=if ($step -eq 'webGrant') {$journal.webRoleId} else {$journal.groupRoleId}
        $scope=if ($step -eq 'webGrant') {$journal.appId} else {$journal.groupId}
        $script:cloud.grants+=@{name=$id;scope=$scope;principalId=$journal.principalId
            roleDefinitionId="/subscriptions/sub/providers/Microsoft.Authorization/roleDefinitions/$role"}
    }
    if ($env:CASE -eq 'foreign_assignment') {
        $script:cloud.grants+=@{name='foreign';scope=$journal.appId;principalId='other'
            roleDefinitionId="/subscriptions/sub/providers/Microsoft.Authorization/roleDefinitions/$($journal.webRoleId)"}
    }
    if ($env:CASE -eq 'wrong_owner') { $script:cloud.identity.tags.ownerToken='other' }
    if ($env:CASE -eq 'role_drift') {
        $script:cloud.roles[$journal.webRoleId].properties.assignableScopes=@('/subscriptions/foreign')
    }
    if ($env:CASE -eq 'extra_federation') {
        $script:cloud.federation+=@{name='foreign';issuer=$issuer;subject='foreign';audiences=@($audience)}
    }
    if ($env:CASE -eq 'missing_recorded') { $script:cloud.roles.Remove($journal.webRoleId) }
    if ($env:CASE -eq 'reappeared') { $journal.removed=@('groupGrant') }
    function Save-RetailState {
        param([hashtable]$State,[string]$Path)
        [IO.File]::WriteAllText($Path,($State | ConvertTo-Json -Depth 20))
    }
    function Get-RoleResource {
        param([hashtable]$Journal,[string]$Id)
        if ($env:CASE -eq 'read_error') { throw 'Synthetic authorization failure.' }
        if ($script:cloud.roles.ContainsKey($Id)) { return $script:cloud.roles[$Id] }
        return $null
    }
    function Invoke-Az {
        param([string[]]$Arguments)
        $op="$($Arguments[0]) $($Arguments[1])"
        if ($Arguments[0] -eq 'role') { $op+=" $($Arguments[2])" }
        if ($Arguments[0] -eq 'identity' -and $Arguments[1] -eq 'federated-credential') {
            $op+=" $($Arguments[2])"
        }
        switch ($op) {
            'identity list' {
                if ($script:cloud.identity) { return $script:cloud.identity }; return
            }
            'identity federated-credential list' { return $script:cloud.federation }
            'role assignment list' { return $script:cloud.grants }
            {$_ -in @('role assignment delete','rest --method',
                'identity federated-credential delete','identity delete')} {
                $saved=Get-Content $journalPath -Raw | ConvertFrom-Json
                if (-not $saved.pending.StartsWith('remove:')) {
                    throw 'Missing pre-write journal.'
                }
                $step=$saved.pending.Substring(7)
                $script:cloud.writes+=@($step)
                if ($env:CASE -eq 'unknown_still_visible' -and $step -eq 'groupGrant') {
                    throw 'Synthetic unknown deletion.'
                }
                switch ($step) {
                    'groupGrant' {
                        $script:cloud.grants=@($script:cloud.grants |
                            Where-Object {$_.name -ne $journal.groupGrantId})
                    }
                    'webGrant' {
                        $script:cloud.grants=@($script:cloud.grants |
                            Where-Object {$_.name -ne $journal.webGrantId})
                    }
                    'groupRole' {$script:cloud.roles.Remove($journal.groupRoleId)}
                    'webRole' {$script:cloud.roles.Remove($journal.webRoleId)}
                    'federation' {$script:cloud.federation=@()}
                    'identity' {$script:cloud.identity=$null}
                    default {throw 'Unexpected delete.'}
                }
                if ($env:CASE -eq 'timeout_observed' -and $step -eq 'groupGrant') {
                    throw 'Synthetic unknown deletion.'
                }
                return
            }
            default {throw "Unexpected Azure mock operation: $op"}
        }
    }
    Assert-CleanupSnapshot $journal
    $reverse=@($steps); [array]::Reverse($reverse)
    foreach ($step in $reverse) {
        if ($step -eq 'groupGrant' -and
            $env:CASE -in @('timeout_observed','unknown_still_visible')) {
            try { Submit-IdentityRemoval $journal $step; throw 'Missing simulated timeout.' }
            catch { if ($_.Exception.Message -cne 'Synthetic unknown deletion.') { throw } }
            if ($journal.pending -cne 'remove:groupGrant') { throw 'Pending delete lost.' }
            $observation=Get-PendingIdentityObservation $journal
            if ($observation.status -cne 'Blocked' -or $observation.stateChanged -or
                $observation.resourceVisible -ne ($env:CASE -eq 'unknown_still_visible') -or
                $script:cloud.writes.Count -ne 1 -or
                $journal.pending -cne 'remove:groupGrant' -or $journal.removed.Count -ne 0) {
                throw 'Unknown delete was replayed or forgotten.'
            }
            exit 0
        } else { Submit-IdentityRemoval $journal $step }
    }
    if ($journal.pending -or ($journal.removed -join ',') -cne ($reverse -join ',') -or
        ($script:cloud.writes -join ',') -cne ($reverse -join ',')) {
        throw 'Cleanup did not finish in reverse order exactly once.'
    }
    Assert-CleanupSnapshot $journal
    """
    result = subprocess.run(
        [pwsh, "-NoProfile", "-Command", script],
        env={**os.environ,
             "IDENTITY_PATH": str(SCENARIO / "scripts" / "Invoke-CheckoutDeployIdentity.ps1"),
             "JOURNAL": str(tmp_path / "journal.json"), "CASE": case},
        capture_output=True, text=True, timeout=90, check=False,
    )
    expected = case in ("success", "timeout_observed", "unknown_still_visible")
    assert (result.returncode == 0) is expected, result.stderr


@pytest.mark.parametrize(
    "case", ["valid", "wrong_app", "wrong_owner", "duplicate_ids",
             "out_of_order", "wrong_pending", "cleanup_valid",
             "cleanup_wrong_order", "cleanup_wrong_pending", "cleanup_false_complete"],
)
def test_identity_journal_binds_owned_estate_and_operation_order(case):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    script = r"""
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    $tokens=$null; $errors=$null
    $ast=[System.Management.Automation.Language.Parser]::ParseFile(
        $env:IDENTITY_PATH,[ref]$tokens,[ref]$errors)
    $node=$ast.FindAll({param($x)
        $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $x.Name -ceq 'Assert-IdentityReceipt'},$true)
    . ([scriptblock]::Create($node[0].Extent.Text))
    $Stage='test'; $Repository='example/repo'
    $subject='repo:example/repo:environment:retailx-copilot-test'
    $SubscriptionId=[guid]'11111111-1111-1111-1111-111111111111'
    $steps=@('identity','federation','webRole','groupRole','webGrant','groupGrant')
    $target=@{groupId='test-group'; appId='test-app'; state=@{
        resourceGroupName='test-group'; location='west';ownerToken='test-owner'}}
    $journal=@{schemaVersion=1;scenario='retailx-github-copilot';stage='test'
        repository=$Repository;subject=$subject;subscriptionId=$SubscriptionId.ToString()
        tenantId='tenant';groupId='test-group';groupName='test-group';location='west'
        appId='test-app';ownerToken='test-owner'
        identityName='id-rxgh-test-12345678901234567890123456789012'
        webRoleId='11111111-1111-1111-1111-111111111111'
        groupRoleId='22222222-2222-2222-2222-222222222222'
        webGrantId='33333333-3333-3333-3333-333333333333'
        groupGrantId='44444444-4444-4444-4444-444444444444'
        completed=@('identity');pending='federation'}
    switch ($env:CASE) {
        'wrong_app' {$journal.appId='foreign-app'}
        'wrong_owner' {$journal.ownerToken='foreign-owner'}
        'duplicate_ids' {$journal.groupRoleId=$journal.webRoleId}
        'out_of_order' {$journal.completed=@('webRole')}
        'wrong_pending' {$journal.pending='webGrant'}
        {$_ -like 'cleanup_*'} {
            $journal.completed=@('identity','federation','webRole')
            $journal.removalStarted=$true
            $journal.removed=@('webRole')
            $journal.pending='remove:federation'
        }
    }
    if ($env:CASE -eq 'cleanup_wrong_order') {$journal.removed=@('identity')}
    if ($env:CASE -eq 'cleanup_wrong_pending') {$journal.pending='remove:identity'}
    if ($env:CASE -eq 'cleanup_false_complete') {$journal.removalCompleted=$true}
    Assert-IdentityReceipt $journal $target 'tenant'
    """
    result = subprocess.run(
        [pwsh, "-NoProfile", "-Command", script],
        env={**os.environ,
             "IDENTITY_PATH": str(SCENARIO / "scripts" / "Invoke-CheckoutDeployIdentity.ps1"),
             "CASE": case},
        capture_output=True, text=True, timeout=30, check=False,
    )
    assert (result.returncode == 0) is (case in ("valid", "cleanup_valid")), result.stderr


@pytest.mark.parametrize(
    "case", ["valid", "wrong_manifest", "wrong_deployment", "wrong_tag", "wrong_app", "pending",
             "malformed_pending"],
)
@pytest.mark.parametrize("target", ["identity", "provenance"])
def test_requires_lifecycle_receipt_and_live_ownership(tmp_path, case, target):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell unavailable")
    subscription = "11111111-1111-1111-1111-111111111111"
    owner = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
    group = "rg-retailxgh-checkout-test01-westeurope"
    app = "app-rxgh-checkout-test01-abcdef"
    receipt = {
        "schemaVersion": 2, "scenario": "retailx-github-copilot", "environmentName": "test01",
        "subscriptionId": subscription, "tenantId": "22222222-2222-2222-2222-222222222222",
        "phase": "ready-pending-telemetry", "location": "westeurope",
        "ownerToken": owner, "resourceGroupName": group, "outputs": {"webAppName": app},
    }
    if case == "wrong_manifest":
        receipt["subscriptionId"] = "33333333-3333-3333-3333-333333333333"
    if case == "pending":
        receipt["pendingFrontend"] = True
    elif case == "malformed_pending":
        receipt["pendingFrontend"] = {}
    directory = tmp_path / ".azure" / "retailx-github-copilot" / "test01"
    directory.mkdir(parents=True)
    (directory / "checkout-state.json").write_text(json.dumps(receipt), encoding="utf-8")
    script = r"""
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $tokens=$null; $errors=$null
    $ast=[System.Management.Automation.Language.Parser]::ParseFile($env:IDENTITY_PATH,[ref]$tokens,[ref]$errors)
    if ($env:TARGET -eq 'provenance') {
        $ast=[System.Management.Automation.Language.Parser]::ParseFile(
            $env:SYNC_PATH,[ref]$tokens,[ref]$errors)
    }
    $functionName=if ($env:TARGET -eq 'provenance') {
        'Assert-ProvenanceLifecycle'
    } else { 'Assert-LifecycleEstate' }
    $node=$ast.FindAll({param($x)
        $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $x.Name -ceq $functionName},$true)
    . ([scriptblock]::Create($node[0].Extent.Text))
    $root=$env:TEST_ROOT
    $SubscriptionId=[guid]'11111111-1111-1111-1111-111111111111'
    $group='rg-retailxgh-checkout-test01-westeurope'; $app='app-rxgh-checkout-test01-abcdef'
    $groupId="/subscriptions/$SubscriptionId/resourceGroups/$group"
    $appId="$groupId/providers/Microsoft.Web/sites/$app"
    $owner='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    function Invoke-Az {
        param([string[]]$Arguments)
        $tags=@{demo='retailx-github-copilot'; managedBy='invoke-retailxgh-checkout'
            environmentId='test01'; ownerToken=$owner; component='checkout-web'}
        if ($env:CASE -eq 'wrong_tag') { $tags.ownerToken='other' }
        switch ("$($Arguments[0]) $($Arguments[1])") {
            'account show' {
                return @{id=$SubscriptionId.ToString()
                    tenantId='22222222-2222-2222-2222-222222222222';user=@{type='user'}}
            }
            'deployment sub' {
                $token=if ($env:CASE -eq 'wrong_deployment') {'other'} else {$owner}
                return @{properties=@{provisioningState='Succeeded'
                    parameters=@{ownerToken=@{value=$token}; environmentName=@{value='test01'}}
                    outputs=@{webAppName=@{value=$app}; resourceGroupId=@{value=$groupId}}}}
            }
            'group show' { return @{id=$groupId;name=$group;tags=$tags} }
            'webapp show' {
                $id=if ($env:CASE -eq 'wrong_app') {"$appId-foreign"} else {$appId}
                return @{id=$id;tags=$tags}
            }
            default { throw 'Unexpected mocked Azure read.' }
        }
    }
    if ($env:TARGET -eq 'provenance') {
        $EnvironmentName='test01'; $Location='westeurope'; $ResourceGroup=$group; $WebAppName=$app
        $TenantId=[guid]'22222222-2222-2222-2222-222222222222'; $OwnerToken=$owner
        $Action='VerifyProvenance'
        function Invoke-RetailAzure {
            param([guid]$SubscriptionId,[string[]]$Arguments,[int]$TimeoutSeconds)
            Invoke-Az $Arguments
        }
        $node=$ast.FindAll({param($x)
            $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $x.Name -ceq 'Assert-ScenarioTarget'},$true)
        . ([scriptblock]::Create($node[0].Extent.Text))
        Assert-ProvenanceLifecycle -RepositoryRoot $root
        Assert-ScenarioTarget
    } else {
        $result=Assert-LifecycleEstate 'test01'
        if ($result.appId -cne $appId) { throw 'Unexpected owned app.' }
    }
    """
    result = subprocess.run(
        [pwsh, "-NoProfile", "-Command", script],
        env={**os.environ,
             "IDENTITY_PATH": str(SCENARIO / "scripts" / "Invoke-CheckoutDeployIdentity.ps1"),
             "SYNC_PATH": str(SYNC), "TEST_ROOT": str(tmp_path), "CASE": case, "TARGET": target},
        capture_output=True, text=True, timeout=30, check=False,
    )
    assert (result.returncode == 0) is (case == "valid"), result.stderr
