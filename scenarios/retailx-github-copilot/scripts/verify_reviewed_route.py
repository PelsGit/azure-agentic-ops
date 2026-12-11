"""Verify a reviewed, merged route transition without accessing Azure."""

import argparse
import datetime as dt
import json
import re
import subprocess

ROUTE = "scenarios/retailx-github-copilot/infra/checkout/price-routes.json"
KEYS = {"PRICE_ROUTE_BE", "PRICE_ROUTE_NL", "ROUTE_CHANGE_REF"}


def fail(message):
    raise ValueError(message)


def timestamp(value):
    try:
        result = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
        if result.utcoffset() is None:
            raise ValueError
        return result
    except (AttributeError, TypeError, ValueError):
        fail("Missing or invalid UTC timestamp.")


def routes(raw):
    if not isinstance(raw, bytes) or len(raw) > 16384:
        fail("Missing or oversized route file.")

    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                fail("Duplicate route key.")
            result[key] = value
        return result

    value = json.loads(raw, object_pairs_hook=unique)
    if (
        not isinstance(value, dict)
        or set(value) != KEYS
        or value["PRICE_ROUTE_BE"] not in ("primary", "legacy")
        or value["PRICE_ROUTE_NL"] != "primary"
        or not isinstance(value["ROUTE_CHANGE_REF"], str)
        or not re.fullmatch(r"[A-Za-z0-9._-]{1,64}", value["ROUTE_CHANGE_REF"])
    ):
        fail("Invalid declared routes.")
    return value


def verify(repository, number, transition, api):
    """Return a proof of GitHub review only, never proof of an Azure write."""
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
        fail("Invalid repository.")
    if not isinstance(number, int) or isinstance(number, bool) or number < 1:
        fail("Invalid pull request number.")
    if transition not in ("Fault", "Fix"):
        fail("Invalid transition.")

    main = api("git/ref/heads/main")["object"]["sha"]
    pr = api(f"pulls/{number}")
    head = pr["head"]["sha"]
    author_id = (pr.get("user") or {}).get("id")
    if (
        not re.fullmatch(r"[0-9a-f]{40}", main)
        or not re.fullmatch(r"[0-9a-f]{40}", head)
        or not isinstance(author_id, int)
        or isinstance(author_id, bool)
        or pr["state"] != "closed"
        or not pr.get("merged_at")
        or pr.get("merge_commit_sha") != main
        or pr["base"]["ref"] != "main"
        or (pr["base"].get("repo") or {}).get("full_name") != repository
        or (pr["head"].get("repo") or {}).get("full_name") != repository
        or (pr.get("merged_by") or {}).get("type") != "User"
    ):
        fail("Expected the latest human-merged same-repository PR to main.")
    merged = timestamp(pr["merged_at"])
    changes = api(f"pulls/{number}/files", pages=True)
    if (
        len(changes) != 1
        or changes[0].get("filename") != ROUTE
        or changes[0].get("status") != "modified"
        or "previous_filename" in changes[0]
    ):
        fail("The merged PR must modify only the route file.")

    reviews = api(f"pulls/{number}/reviews", pages=True)
    latest = {}
    for review in reviews:
        user = review.get("user") or {}
        if user.get("type") != "User" or review.get("state") not in (
            "APPROVED", "CHANGES_REQUESTED", "DISMISSED",
        ):
            continue
        if timestamp(review.get("submitted_at")) > merged:
            continue
        user_id = user.get("id")
        if not isinstance(user_id, int):
            fail("Review identity is missing.")
        if user_id not in latest or timestamp(review["submitted_at"]) >= timestamp(
            latest[user_id]["submitted_at"]
        ):
            latest[user_id] = review
    if any(item["state"] == "CHANGES_REQUESTED" for item in latest.values()):
        fail("A human change request remains outstanding.")
    if not any(
        item["state"] == "APPROVED"
        and item.get("commit_id") == head
        and item["user"]["id"] != author_id
        for item in latest.values()
    ):
        fail("An independent human must approve the exact PR head before merge.")

    check_name = "retailx-copilot-test-gate" if transition == "Fix" else "retailx-copilot-ci"
    check_path = f"commits/{head}/check-runs?check_name={check_name}&filter=all&per_page=100"
    pages = api(check_path, pages=True)
    if (
        not isinstance(pages, list)
        or not pages
        or not all(
            isinstance(page, dict) and isinstance(page.get("check_runs"), list) for page in pages
        )
        or not isinstance(pages[0].get("total_count"), int)
        or pages[0]["total_count"] >= 1000
        or sum(len(page["check_runs"]) for page in pages) != pages[0]["total_count"]
    ):
        fail("Exact-head check history is incomplete.")
    checks = [
        item
        for page in pages
        for item in page["check_runs"]
        if item.get("name") == check_name
        and (item.get("app") or {}).get("slug") == "github-actions"
    ]
    if not checks:
        fail("No exact-head offline check was found.")
    check = max(checks, key=lambda item: item["id"])
    if (
        check.get("head_sha") != head
        or check.get("status") != "completed"
        or check.get("conclusion") != "success"
        or timestamp(check.get("completed_at")) > merged
    ):
        fail("The latest offline check must pass on the PR head before merge.")

    parents = api(f"git/commits/{main}").get("parents")
    if not isinstance(parents, list) or not parents:
        fail("Merge parent unavailable.")
    parent = parents[0].get("sha", "")
    if not re.fullmatch(r"[0-9a-f]{40}", parent):
        fail("Invalid merge parent.")
    merged_files = api(f"compare/{parent}...{main}").get("files")
    if (
        not isinstance(merged_files, list)
        or len(merged_files) != 1
        or merged_files[0].get("filename") != ROUTE
        or merged_files[0].get("status") != "modified"
        or "previous_filename" in merged_files[0]
    ):
        fail("The merged commit must modify only the route file.")
    previous = routes(api(f"contents/{ROUTE}?ref={parent}", raw=True))
    declared = routes(api(f"contents/{ROUTE}?ref={main}", raw=True))
    candidate = routes(api(f"contents/{ROUTE}?ref={head}", raw=True))
    if candidate != declared:
        fail("Merged routes differ from the reviewed PR head.")
    old_be, new_be = previous["PRICE_ROUTE_BE"], declared["PRICE_ROUTE_BE"]
    old_ref, new_ref = previous["ROUTE_CHANGE_REF"], declared["ROUTE_CHANGE_REF"]
    if transition == "Fault":
        if old_be != "primary" or new_be != "legacy" or new_ref in ("baseline", old_ref):
            fail("Fault must introduce a new Belgian legacy route reference.")
    elif old_be != "legacy" or new_be != "primary" or old_ref == "baseline" or new_ref != old_ref:
        fail("Fix must restore the same Belgian fault to primary.")
    if api("git/ref/heads/main")["object"]["sha"] != main:
        fail("Main moved during verification.")
    return {"pullRequest": number, "mergeCommit": main, "head": head, "transition": transition,
            "routes": declared}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--pull-request", required=True, type=int)
    parser.add_argument("--transition", required=True, choices=("Fault", "Fix"))
    args = parser.parse_args()

    def api(path, *, pages=False, raw=False):
        command = ["gh", "api"]
        if pages:
            command.extend(("--paginate", "--slurp"))
        if raw:
            command.extend(("-H", "Accept: application/vnd.github.raw"))
        data = subprocess.check_output(
            [*command, f"repos/{args.repository}/{path}"], timeout=60,
        )
        if raw:
            return data
        result = json.loads(data)
        if pages and isinstance(result, list) and all(isinstance(page, list) for page in result):
            return [item for page in result for item in page]
        return result

    try:
        result = verify(args.repository, args.pull_request, args.transition, api)
    except (ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        raise SystemExit(f"Reviewed route verification failed: {error}") from error
    print(json.dumps(result))


if __name__ == "__main__":
    main()
