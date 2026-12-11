"""Offline tests of the unprivileged scenario workflow and gate."""

import copy
import json
import re
import shlex
import subprocess
import sys
import textwrap
from pathlib import Path
from unittest.mock import patch

import pytest

ROOT = Path(__file__).resolve().parents[3]
WORKFLOWS = ROOT / ".github" / "workflows"
ROUTE = "scenarios/retailx-github-copilot/deploy/price-routes.json"
BASE = "a" * 40
HEAD = "b" * 40
REPO = "example/repository"


def source(suffix):
    return (WORKFLOWS / f"retailx-github-copilot-{suffix}.yml").read_text(encoding="utf-8")


def gate_script():
    match = re.search(r"(?ms)^          python - <<'PY'\n(.*?)^          PY$", source("test"))
    assert match
    return textwrap.dedent(match.group(1))


def pull():
    return {
        "number": 7,
        "state": "open",
        "head": {"sha": HEAD, "repo": {"full_name": REPO}},
        "base": {"sha": BASE, "ref": "main", "repo": {"full_name": REPO}},
        "user": {"login": "Copilot", "type": "Bot"},
        "labels": [],
    }


def execute_gate(monkeypatch, tmp_path, pr=None, pages=None, files=None, env=None):
    pr = copy.deepcopy(pr if pr is not None else pull())
    pages = copy.deepcopy(pages if pages is not None else [[pr]])
    files = copy.deepcopy(
        files if files is not None else [{"filename": ROUTE, "status": "modified"}]
    )
    values = {
        "REPOSITORY": REPO,
        "PR_NUMBER": "7",
        "BASE_SHA": BASE,
        "HEAD_SHA": HEAD,
        "RUNNER_TEMP": str(tmp_path),
    }
    values.update(env or {})
    for key, value in values.items():
        monkeypatch.setenv(key, value)
    calls = []

    def api(args):
        calls.append(args)
        path = args[-1]
        if "/commits/" in path:
            assert args[2:4] == ["--paginate", "--slurp"]
            return json.dumps(pages).encode()
        if "/pulls/" in path:
            return json.dumps(pr).encode()
        if "/compare/" in path:
            return json.dumps({"files": files}).encode()
        if "/contents/" in path:
            assert args[2:4] == ["-H", "Accept: application/vnd.github.raw"]
            assert path.endswith(f"{ROUTE}?ref={HEAD}")
            return b'{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_NL":"primary"}'
        raise AssertionError(args)

    with patch.object(subprocess, "check_output", side_effect=api):
        exec(compile(gate_script(), "<gate>", "exec"), {})
    return calls


@pytest.mark.parametrize("suffix", ["ci", "test"])
def test_unprivileged_pinned_workflows(suffix):
    workflow = source(suffix)
    assert "permissions:\n  contents: read" in workflow
    assert "timeout-minutes:" in workflow and "cancel-in-progress: true" in workflow
    for forbidden in ("id-token:", "environment:", "secrets.", ": write", "azure/login"):
        assert forbidden not in workflow
    uses = re.findall(r"^\s*(?:-\s*)?uses:\s*(.+)$", workflow, re.M)
    assert uses
    for action in uses:
        assert re.fullmatch(r"[\w.-]+/[\w./-]+@[0-9a-f]{40} # v[\w.-]+", action)
    assert "persist-credentials: false" in workflow
    assert not re.search(r"(?m)^\s+run:.*\$\{\{", workflow)


def test_ci_runs_scenario_checks_only():
    workflow = source("ci")
    for expected in (
        "--require-hashes -r requirements-dev.lock",
        "python -m pytest scenarios/retailx-github-copilot/tests",
        "python -m ruff check",
        "check_routes.py scenarios/retailx-github-copilot/deploy/price-routes.json",
    ):
        assert expected in workflow
    assert "--healthy" not in workflow
    assert "--deselect" not in workflow


@pytest.mark.parametrize(
    ("be_route", "ci_status", "gate_status"),
    [("primary", 0, 0), ("legacy", 0, 1), ("unknown", 1, 1)],
)
def test_ci_allows_valid_fault_but_gate_requires_healthy(
    tmp_path, be_route, ci_status, gate_status
):
    candidate = tmp_path / "routes.json"
    candidate.write_text(json.dumps({"PRICE_ROUTE_BE": be_route, "PRICE_ROUTE_NL": "primary"}))
    for workflow, route_argument, status in (
        ("ci", ROUTE, ci_status),
        ("test", "$RUNNER_TEMP/retailx-candidate-routes.json", gate_status),
    ):
        commands = re.findall(r"^\s+run: (python \S*check_routes\.py .+)$", source(workflow), re.M)
        assert len(commands) == 1
        command = shlex.split(commands[0])
        assert command[0] == "python" and route_argument in command
        command[0] = sys.executable
        command[command.index(route_argument)] = str(candidate)
        result = subprocess.run(command, cwd=ROOT, capture_output=True, check=False)
        assert result.returncode == status


def test_gate_handoff_and_no_pr_checkout():
    workflow = source("test")
    assert workflow.startswith("name: Retailx GitHub Copilot test gate\n")
    assert "branches: [main]" in workflow
    trigger = workflow.split("\non:\n", 1)[1].split("\npermissions:", 1)[0]
    assert "    paths:\n      - scenarios/retailx-github-copilot/deploy/**\n" in trigger
    assert "labeled, unlabeled" in workflow
    assert "ref: ${{ github.event.pull_request.base.sha }}" in workflow
    assert "ref: ${{ github.event.pull_request.head.sha }}" not in workflow
    assert 'check_routes.py "$RUNNER_TEMP/retailx-candidate-routes.json" --healthy' in workflow
    assert workflow.index("Verify the current PR") < workflow.index("Check out trusted base")
    assert "${{" not in gate_script()


def test_gate_job_skips_unlabelled_non_copilot_prs():
    workflow = source("test")
    match = re.search(r"(?ms)^  gate:\n.*?^    if: >-\n(.*?)^    runs-on:", workflow)
    assert match
    condition = " ".join(match.group(1).split())
    assert condition == (
        "(github.event.pull_request.user.login == 'Copilot' && "
        "github.event.pull_request.user.type == 'Bot') || "
        "contains(github.event.pull_request.labels.*.name, 'retailx-copilot-test-deploy')"
    )


def test_authorized_copilot_and_exact_head(monkeypatch, tmp_path):
    calls = execute_gate(monkeypatch, tmp_path)
    assert len(calls) == 4
    assert f"compare/{BASE}...{HEAD}" in calls[2][-1]
    assert (tmp_path / "retailx-candidate-routes.json").is_file()


def test_label_authorizes_non_bot(monkeypatch, tmp_path):
    pr = pull()
    pr["user"] = {"login": "human", "type": "User"}
    pr["labels"] = [{"name": "retailx-copilot-test-deploy"}]
    execute_gate(monkeypatch, tmp_path, pr=pr)


def test_live_authorization_rejects_removed_label(monkeypatch, tmp_path):
    event_pr = pull()
    event_pr["user"] = {"login": "human", "type": "User"}
    event_pr["labels"] = [{"name": "retailx-copilot-test-deploy"}]
    current_pr = copy.deepcopy(event_pr)
    current_pr["labels"] = []
    with pytest.raises(SystemExit, match="not authorized"):
        execute_gate(monkeypatch, tmp_path, pr=current_pr, pages=[[event_pr]])
    assert not (tmp_path / "retailx-candidate-routes.json").exists()


@pytest.mark.parametrize(
    "change",
    [
        lambda p: p.update(state="closed"),
        lambda p: p["head"].update(sha="c" * 40),
        lambda p: p["head"].update(repo={"full_name": "fork/repository"}),
        lambda p: p["base"].update(ref="other"),
        lambda p: p["base"].update(sha="d" * 40),
        lambda p: p.update(user={"login": "Copilot", "type": "User"}),
        lambda p: p.update(user={"login": "human", "type": "User"}),
    ],
)
def test_rejects_stale_or_unauthorized_pr(monkeypatch, tmp_path, change):
    pr = pull()
    change(pr)
    with pytest.raises(SystemExit):
        execute_gate(monkeypatch, tmp_path, pr=pr, pages=[[pull()]])
    assert not (tmp_path / "retailx-candidate-routes.json").exists()


@pytest.mark.parametrize("pages", [[], [[]], [[pull()], [pull()]]])
def test_requires_single_associated_pr_across_pages(monkeypatch, tmp_path, pages):
    with pytest.raises(SystemExit):
        execute_gate(monkeypatch, tmp_path, pages=pages)


@pytest.mark.parametrize(
    "files",
    [
        [],
        [{"filename": ROUTE, "status": "added"}],
        [{"filename": ROUTE, "status": "renamed", "previous_filename": "old"}],
        [{"filename": ROUTE, "status": "modified"}] * 300,
    ],
)
def test_rejects_wrong_or_truncated_compare(monkeypatch, tmp_path, files):
    with pytest.raises(SystemExit):
        execute_gate(monkeypatch, tmp_path, files=files)
    assert not (tmp_path / "retailx-candidate-routes.json").exists()


def test_rejects_route_plus_any_other_file(monkeypatch, tmp_path):
    files = [
        {"filename": ROUTE, "status": "modified"},
        {"filename": "other", "status": "modified"},
    ]
    with pytest.raises(SystemExit):
        execute_gate(monkeypatch, tmp_path, files=files)
    assert not (tmp_path / "retailx-candidate-routes.json").exists()


def test_rejects_untrusted_sha_before_api(monkeypatch, tmp_path):
    with pytest.raises(SystemExit):
        execute_gate(monkeypatch, tmp_path, env={"HEAD_SHA": "x; echo injected"})
