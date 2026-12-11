"""Tests for read-only GitHub review and fault-to-fix verification."""

import importlib.util
import json
from pathlib import Path

import pytest

SCENARIO = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "verify_reviewed_route", SCENARIO / "scripts" / "verify_reviewed_route.py",
)
assert SPEC and SPEC.loader
VERIFY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFY)

HEAD, MERGE, PARENT = "a" * 40, "b" * 40, "c" * 40
REPO = "example/repo"
FIX_CHECK_PATH = (
    f"commits/{HEAD}/check-runs?check_name=retailx-copilot-test-gate&filter=all&per_page=100"
)
BEFORE = {"PRICE_ROUTE_BE": "legacy", "PRICE_ROUTE_NL": "primary",
          "ROUTE_CHANGE_REF": "CHG-example"}
AFTER = {**BEFORE, "PRICE_ROUTE_BE": "primary"}


def fixture():
    file = {"filename": VERIFY.ROUTE, "status": "modified"}
    return {
        "git/ref/heads/main": {"object": {"sha": MERGE}},
        "pulls/7": {
            "state": "closed", "merged_at": "2026-01-02T00:00:00Z",
            "merge_commit_sha": MERGE, "merged_by": {"type": "User"},
            "base": {"ref": "main", "repo": {"full_name": REPO}},
            "head": {"sha": HEAD, "repo": {"full_name": REPO}},
            "user": {"id": 1},
        },
        "pulls/7/files": [file],
        "pulls/7/reviews": [{
            "state": "APPROVED", "commit_id": HEAD, "user": {"id": 2, "type": "User"},
            "submitted_at": "2026-01-01T22:00:00Z",
        }],
        FIX_CHECK_PATH: [{
            "total_count": 1,
            "check_runs": [{
                "id": 3, "name": "retailx-copilot-test-gate", "app": {"slug": "github-actions"},
                "head_sha": HEAD, "status": "completed", "conclusion": "success",
                "completed_at": "2026-01-01T23:00:00Z",
            }],
        }],
        f"git/commits/{MERGE}": {"parents": [{"sha": PARENT}]},
        f"compare/{PARENT}...{MERGE}": {"files": [file]},
        f"contents/{VERIFY.ROUTE}?ref={PARENT}": json.dumps(BEFORE).encode(),
        f"contents/{VERIFY.ROUTE}?ref={MERGE}": json.dumps(AFTER).encode(),
        f"contents/{VERIFY.ROUTE}?ref={HEAD}": json.dumps(AFTER).encode(),
    }


def call(data, transition="Fix"):
    def api(path, *, pages=False, raw=False):
        return data[path]

    return VERIFY.verify(REPO, 7, transition, api)


def test_reviewed_same_fault_fix():
    result = call(fixture())
    assert result["head"] == HEAD
    assert result["routes"] == AFTER
    assert "Azure" not in result


def test_main_moving_invalidates_observation():
    data = fixture()
    reads = 0

    def api(path, *, pages=False, raw=False):
        nonlocal reads
        if path == "git/ref/heads/main":
            reads += 1
            if reads == 2:
                return {"object": {"sha": "d" * 40}}
        return data[path]

    with pytest.raises(ValueError, match="Main moved"):
        VERIFY.verify(REPO, 7, "Fix", api)


@pytest.mark.parametrize(
    "case",
    ["unmerged", "wrong_base", "fork", "self_approval", "stale_review", "change_requested",
     "late_approval", "wrong_check", "failed_check", "late_check", "extra_pr_file",
     "extra_merge_file", "different_merge", "unrelated_fault", "wrong_reference", "nl_changed",
     "incomplete_check_history"],
)
def test_rejects_unreviewed_stale_or_unrelated_fix(case):
    data = fixture()
    pr = data["pulls/7"]
    review = data["pulls/7/reviews"][0]
    check = data[FIX_CHECK_PATH][0]["check_runs"][0]
    if case == "unmerged":
        pr["merged_at"] = None
    elif case == "wrong_base":
        pr["base"]["ref"] = "elsewhere"
    elif case == "fork":
        pr["head"]["repo"]["full_name"] = "other/repo"
    elif case == "self_approval":
        review["user"]["id"] = 1
    elif case == "stale_review":
        review["commit_id"] = PARENT
    elif case == "change_requested":
        data["pulls/7/reviews"].append({
            "state": "CHANGES_REQUESTED", "commit_id": HEAD,
            "user": {"id": 3, "type": "User"}, "submitted_at": "2026-01-01T23:30:00Z",
        })
    elif case == "late_approval":
        review["submitted_at"] = "2026-01-02T00:01:00Z"
    elif case == "wrong_check":
        check["head_sha"] = PARENT
    elif case == "failed_check":
        check["conclusion"] = "failure"
    elif case == "late_check":
        check["completed_at"] = "2026-01-02T00:01:00Z"
    elif case == "extra_pr_file":
        data["pulls/7/files"].append({"filename": "other", "status": "modified"})
    elif case == "extra_merge_file":
        data[f"compare/{PARENT}...{MERGE}"]["files"].append(
            {"filename": "other", "status": "modified"},
        )
    elif case == "different_merge":
        data[f"contents/{VERIFY.ROUTE}?ref={MERGE}"] = json.dumps(BEFORE).encode()
    elif case == "unrelated_fault":
        data[f"contents/{VERIFY.ROUTE}?ref={PARENT}"] = json.dumps(AFTER).encode()
    elif case == "wrong_reference":
        altered = {**AFTER, "ROUTE_CHANGE_REF": "CHG-different"}
        data[f"contents/{VERIFY.ROUTE}?ref={HEAD}"] = json.dumps(altered).encode()
        data[f"contents/{VERIFY.ROUTE}?ref={MERGE}"] = json.dumps(altered).encode()
    elif case == "nl_changed":
        altered = {**AFTER, "PRICE_ROUTE_NL": "legacy"}
        data[f"contents/{VERIFY.ROUTE}?ref={HEAD}"] = json.dumps(altered).encode()
        data[f"contents/{VERIFY.ROUTE}?ref={MERGE}"] = json.dumps(altered).encode()
    elif case == "incomplete_check_history":
        data[FIX_CHECK_PATH][0]["total_count"] = 2
    with pytest.raises(ValueError):
        call(data)


def test_reviewed_fault_requires_new_reference():
    data = fixture()
    check = data.pop(FIX_CHECK_PATH)
    check[0]["check_runs"][0]["name"] = "retailx-copilot-ci"
    data[f"commits/{HEAD}/check-runs?check_name=retailx-copilot-ci&filter=all&per_page=100"] = check
    data[f"contents/{VERIFY.ROUTE}?ref={PARENT}"] = json.dumps(
        {**AFTER, "ROUTE_CHANGE_REF": "baseline"},
    ).encode()
    data[f"contents/{VERIFY.ROUTE}?ref={HEAD}"] = json.dumps(BEFORE).encode()
    data[f"contents/{VERIFY.ROUTE}?ref={MERGE}"] = json.dumps(BEFORE).encode()
    assert call(data, "Fault")["routes"]["PRICE_ROUTE_BE"] == "legacy"
    data[f"contents/{VERIFY.ROUTE}?ref={PARENT}"] = json.dumps(AFTER).encode()
    with pytest.raises(ValueError):
        call(data, "Fault")
