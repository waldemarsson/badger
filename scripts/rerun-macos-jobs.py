#!/usr/bin/env python3
"""Rerun macOS jobs that GitHub cancelled because it had no runner for them.

GitHub cancels such a job after about 15 minutes with zero steps and the annotation in
NOT_ACQUIRED. .github/workflows/rerun-macos-jobs.yml runs this on a schedule. It keeps no state:
the run attempt number says how many reruns there have been. See docs/development-notes.md.

Needs `gh` with GH_TOKEN (actions: write, checks: read, pull-requests: read) and GITHUB_REPOSITORY.
Stdlib only; it and its tests run on ubuntu-latest with the image's python3.
"""

import datetime
import json
import os
import subprocess
import sys
import urllib.parse

WORKFLOWS = ("ios.yml", "mac.yml")
MACOS_LABEL = "xcode-27"
NOT_ACQUIRED = "The job was not acquired by Runner"
# Minutes to wait after attempt 1, 2, ... before rerunning. The length is the rerun limit.
PAUSES = (5, 10, 20, 40, 80)
# Five reruns with their pauses and 15-minute waits fit in half a day.
LOOKBACK = datetime.timedelta(days=2)


def gh_api(path, method="GET"):
    result = subprocess.run(
        ["gh", "api", "--method", method, path],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True,
    )
    if result.returncode != 0:
        raise RuntimeError("%s %s: %s" % (method, path, result.stderr.strip()))
    return json.loads(result.stdout) if result.stdout.strip() else None


def parse_time(value):
    return datetime.datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)


def branch_of(run):
    return run["event"], (run["head_repository"] or {}).get("full_name"), run["head_branch"]


def is_superseded(run, runs):
    """Rerunning an old run would also cancel the newer one: they share a concurrency group."""
    return any(r["run_number"] > run["run_number"] and branch_of(r) == branch_of(run) for r in runs)


def is_head_of_open_pr(repo, run, api):
    # run["pull_requests"] is empty for closed PRs and forks, so look the PR up by branch.
    if not run["head_repository"]:
        return False
    head = "%s:%s" % (run["head_repository"]["owner"]["login"], run["head_branch"])
    pulls = api("repos/%s/pulls?state=open&head=%s" % (repo, urllib.parse.quote(head, safe="")))
    return any(pull["head"]["sha"] == run["head_sha"] for pull in pulls)


def was_never_acquired(repo, job, api):
    if job["conclusion"] != "cancelled" or job["steps"] or MACOS_LABEL not in job["labels"]:
        return False
    # Superseded and hand-cancelled jobs can have zero steps too; only the annotation differs.
    annotations = api("repos/%s/check-runs/%d/annotations" % (repo, job["id"]))
    return any(NOT_ACQUIRED in (a["message"] or "") for a in annotations)


def decide(repo, run, runs, now, api):
    """Return (action, detail, job to rerun), where action is "rerun", "wait", "stop" or "skip"."""
    if run["status"] != "completed" or run["conclusion"] not in ("cancelled", "failure"):
        return "skip", "still running or not red", None
    if is_superseded(run, runs):
        return "skip", "superseded by a newer run", None

    jobs = api("repos/%s/actions/runs/%d/jobs?filter=latest&per_page=100" % (repo, run["id"]))["jobs"]
    unfinished = [j for j in jobs if j["conclusion"] not in ("success", "skipped", "neutral")]
    if not unfinished or not all(was_never_acquired(repo, j, api) for j in unfinished):
        return "skip", "a job failed, timed out or was cancelled for another reason", None
    if run["event"] == "pull_request" and not is_head_of_open_pr(repo, run, api):
        return "skip", "the PR is closed or has a newer commit", None

    attempt = run["run_attempt"]
    if attempt > len(PAUSES):
        return "stop", "no runner after %d reruns; rerun it by hand" % (attempt - 1), None
    due = max(parse_time(j["completed_at"]) for j in unfinished) + datetime.timedelta(minutes=PAUSES[attempt - 1])
    if now < due:
        return "wait", "rerun %d of %d is due at %s UTC" % (attempt, len(PAUSES), due.strftime("%H:%M")), None
    # iOS and Mac runs have one macOS job each. GitHub accepts one job rerun per attempt, so a second
    # stuck job would wait for the next sweep.
    return "rerun", "rerun %d of %d" % (attempt, len(PAUSES)), unfinished[0]


def sweep(repo, now, api):
    """Handle every recent run. Return (summary lines, error messages)."""
    lines, errors = [], []
    since = (now - LOOKBACK).strftime("%Y-%m-%dT%H:%M:%SZ")
    for workflow in WORKFLOWS:
        try:
            # Newest first, so a busy period drops the oldest runs, never the superseding ones.
            runs = api(
                "repos/%s/actions/workflows/%s/runs?per_page=100&created=%s"
                % (repo, workflow, urllib.parse.quote(">=" + since))
            )["workflow_runs"]
        except RuntimeError as error:
            errors.append(str(error))
            continue
        for run in runs:
            try:
                action, detail, job = decide(repo, run, runs, now, api)
                if job:
                    api("repos/%s/actions/jobs/%d/rerun" % (repo, job["id"]), method="POST")
            except RuntimeError as error:
                errors.append(str(error))
                continue
            if action != "skip":
                # No branch or workflow name: PR authors choose them and this is rendered Markdown.
                lines.append("- **%s** [%s #%d](%s): %s" % (action, workflow, run["run_number"], run["html_url"], detail))
    return lines, errors


def main():
    now = datetime.datetime.now(datetime.timezone.utc)
    lines, errors = sweep(os.environ["GITHUB_REPOSITORY"], now, gh_api)
    summary = "### macOS jobs without a runner\n\n%s\n" % ("\n".join(lines) or "Nothing to rerun.")
    print(summary)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
            f.write(summary)
    for error in errors:
        print("::error::%s" % error.replace("\n", " "))
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())

# AC2 probe
