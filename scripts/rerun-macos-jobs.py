#!/usr/bin/env python3
"""Rerun macOS jobs that GitHub cancelled because it had no runner for them.

GitHub cancels such a job after about 15 minutes with zero steps and the annotation in
NOT_ACQUIRED. .github/workflows/rerun-macos-jobs.yml runs this in two ways. With WATCH_RUN_ID it
follows that run until it needs no more reruns; without, it sweeps all recent runs once, as a backup.
Neither keeps state: GitHub's run attempt number says how many reruns there have been, so they can
overlap. See docs/development-notes.md.

Needs `gh` with GH_TOKEN (actions: write, checks: read, contents: read, pull-requests: read) and
GITHUB_REPOSITORY.
Stdlib only; it and its tests run on ubuntu-latest with the image's python3.
"""

import datetime
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse

<<<<<<< HEAD
WORKFLOWS = ("ios.yml", "mac.yml", "release.yml")
RELEASE_PATH = ".github/workflows/release.yml"
PUBLISH_JOB = "release-macos"
=======
WORKFLOWS = ("ios.yml", "mac.yml")
>>>>>>> origin/main
THIS_WORKFLOW = "rerun-macos-jobs.yml"
MACOS_LABEL = "xcode-27"
NOT_ACQUIRED = "The job was not acquired by Runner"
# Minutes to wait after attempt 1, 2, ... before rerunning. The length is the rerun limit.
PAUSES = (5, 10, 20, 40, 80)
# Five reruns with their pauses and 15-minute waits fit in half a day.
LOOKBACK = datetime.timedelta(days=2)
# How often a watcher looks at its run and the off switch. No longer than the first pause, so it never
# makes a rerun late; not much shorter, because all jobs share 1,000 API requests an hour.
POLL = datetime.timedelta(minutes=5)
# An hour of API errors in a row.
MAX_ERRORS = 12


def gh_api(path, method="GET"):
    result = subprocess.run(
        ["gh", "api", "--method", method, path],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True,
    )
    if result.returncode != 0:
        raise RuntimeError("%s %s: %s" % (method, path, result.stderr.strip()))
    return json.loads(result.stdout) if result.stdout.strip() else None


def utc_now():
    return datetime.datetime.now(datetime.timezone.utc)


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


<<<<<<< HEAD
def version_of(tag):
    return [int(number) for number in re.findall(r"\d+", tag)]


def why_not_release(repo, run, runs, api):
    """Return why this release run must not be rerun, or None. A rerun can publish the release."""
    tag = run["head_branch"]
    refs = api("repos/%s/git/matching-refs/tags/v" % repo)
    tags = {ref["ref"][len("refs/tags/"):] for ref in refs}
    if tag not in tags:
        return "the tag no longer exists"
    # Newer by version or by push: a hotfix for an older version is pushed later.
    pushed_later = {r["head_branch"] for r in runs if r["run_number"] > run["run_number"]}
    if any(t != tag and (t in pushed_later or version_of(t) > version_of(tag)) for t in tags):
        return "a newer version tag exists"
    if any(r["tag_name"] == tag for r in api("repos/%s/releases?per_page=100" % repo)):
        return "the release is already published"
    # Every attempt: one that got no runner after a failed one must not hide the failure.
    jobs = api("repos/%s/actions/runs/%d/jobs?filter=all&per_page=100" % (repo, run["id"]))["jobs"]
    if any(j["name"] == PUBLISH_JOB and j["steps"] and j["conclusion"] != "success" for j in jobs):
        return "the publishing job started and then failed"
    return None


=======
>>>>>>> origin/main
def branch_exists(repo, run, api):
    # Matches by prefix and returns an empty list, not a 404, when there is none.
    refs = api("repos/%s/git/matching-refs/heads/%s" % (repo, urllib.parse.quote(run["head_branch"])))
    return any(ref["ref"] == "refs/heads/" + run["head_branch"] for ref in refs)


def was_never_acquired(repo, job, api):
    if job["conclusion"] != "cancelled" or job["steps"] or MACOS_LABEL not in job["labels"]:
        return False
    # Superseded and hand-cancelled jobs can have zero steps too; only the annotation differs.
    annotations = api("repos/%s/check-runs/%d/annotations" % (repo, job["id"]))
    return any(NOT_ACQUIRED in (a["message"] or "") for a in annotations)


def decide(repo, run, runs, now, api):
    """Return (action, detail, extra), where action is "rerun", "wait", "stop" or "skip".

    extra is the job to rerun for "rerun" and the time the rerun is due for "wait".
    """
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
<<<<<<< HEAD
    if run["path"] == RELEASE_PATH:
        reason = why_not_release(repo, run, runs, api)
        if reason:
            return "skip", reason, None
    elif run["event"] != "pull_request" and not branch_exists(repo, run, api):
=======
    if run["event"] != "pull_request" and not branch_exists(repo, run, api):
>>>>>>> origin/main
        return "skip", "the branch no longer exists", None

    attempt = run["run_attempt"]
    if attempt > len(PAUSES):
        return "stop", "no runner after %d reruns; rerun it by hand" % (attempt - 1), None
    due = max(parse_time(j["completed_at"]) for j in unfinished) + datetime.timedelta(minutes=PAUSES[attempt - 1])
    if now < due:
        return "wait", "rerun %d of %d is due at %s UTC" % (attempt, len(PAUSES), due.strftime("%H:%M")), due
<<<<<<< HEAD
    # A run never has two macOS jobs waiting at once, and GitHub accepts one job rerun per attempt. It
    # also reruns the jobs that need this one, so Release goes on to publish after its Mac gates.
=======
    # iOS and Mac runs have one macOS job each. GitHub accepts one job rerun per attempt, so a second
    # stuck job would wait for the next attempt.
>>>>>>> origin/main
    return "rerun", "rerun %d of %d" % (attempt, len(PAUSES)), unfinished[0]


def rerun_job(repo, run, job, api):
    """Rerun the job and return True, or return False if its run has moved on since it was read.

    A watcher and a sweep can both decide to rerun the same attempt. This check stops the later one;
    if both pass it, GitHub refuses the second request because the run is no longer completed.
    """
    latest = api("repos/%s/actions/runs/%d" % (repo, run["id"]))
    if latest["status"] != "completed" or latest["run_attempt"] != run["run_attempt"]:
        return False
    api("repos/%s/actions/jobs/%d/rerun" % (repo, job["id"]), method="POST")
    return True


def summary_line(action, run, detail):
    # No branch or workflow name: PR authors choose them and this is rendered Markdown.
    return "- **%s** [run %d](%s): %s" % (action, run["id"], run["html_url"], detail)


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
                action, detail, extra = decide(repo, run, runs, now, api)
                if action == "rerun" and not rerun_job(repo, run, extra, api):
                    continue
            except RuntimeError as error:
                errors.append(str(error))
                continue
            if action != "skip":
                lines.append(summary_line(action, run, detail))
    return lines, errors


def watch(repo, run_id, clock, sleep, api):
    """Follow one run until it needs no more reruns. Return (summary lines, error messages).

    Doesn't rely on another event: a rerun made with GITHUB_TOKEN may not trigger one.
    """
    lines, errors = [], []
    while len(errors) < MAX_ERRORS:
        wake = clock() + POLL
        try:
            # Disabling the workflow does not cancel this job, so look before every rerun.
            if api("repos/%s/actions/workflows/%s" % (repo, THIS_WORKFLOW))["state"] != "active":
                return lines + ["- **stop**: %s is turned off" % THIS_WORKFLOW], []
            run = api("repos/%s/actions/runs/%d" % (repo, run_id))
            if run["status"] == "completed":
<<<<<<< HEAD
                # Newest first, so the first page has any run that supersedes this one. For a release
                # that can be a run for another tag.
                path = "repos/%s/actions/workflows/%d/runs?per_page=100" % (repo, run["workflow_id"])
                if run["path"] != RELEASE_PATH:
                    path += "&branch=" + urllib.parse.quote(run["head_branch"], safe="")
                runs = api(path)["workflow_runs"]
=======
                # Newest first, so the first page has any run that supersedes this one.
                runs = api(
                    "repos/%s/actions/workflows/%d/runs?per_page=100&branch=%s"
                    % (repo, run["workflow_id"], urllib.parse.quote(run["head_branch"], safe=""))
                )["workflow_runs"]
>>>>>>> origin/main
                action, detail, extra = decide(repo, run, runs, clock(), api)
                line = summary_line(action, run, detail)
                print(line, flush=True)
                if action in ("skip", "stop"):
                    return lines + [line], []
                if action == "wait":
                    wake = min(wake, extra)
                elif rerun_job(repo, run, extra, api):
                    lines.append(line)
            errors = []
        except RuntimeError as error:
            print(error, flush=True)
            errors.append(str(error))
        sleep(max(0, (wake - clock()).total_seconds()))
    return lines, errors[-1:]


def main():
    repo, run_id = os.environ["GITHUB_REPOSITORY"], os.environ.get("WATCH_RUN_ID")
    if run_id:
        lines, errors = watch(repo, int(run_id), utc_now, time.sleep, gh_api)
    else:
        lines, errors = sweep(repo, utc_now(), gh_api)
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
