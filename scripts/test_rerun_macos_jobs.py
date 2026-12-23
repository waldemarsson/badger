"""Tests for rerun-macos-jobs.py. Run: python3 -m unittest scripts/test_rerun_macos_jobs.py -v

fixtures/rerun_macos_jobs.json holds real GitHub API responses for this repo's runs, trimmed to the
fields the script reads. GitHub does not keep past PR state, so the tests supply the open PRs.
"""

import contextlib
import copy
import datetime
import importlib.util
import io
import json
import os
import re
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = "waldemarsson/badger"

spec = importlib.util.spec_from_file_location("rerun_macos_jobs", os.path.join(HERE, "rerun-macos-jobs.py"))
rerun = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rerun)

with open(os.path.join(HERE, "fixtures", "rerun_macos_jobs.json")) as f:
    RECORDED = json.load(f)


class FakeGitHub:
    """Answers the script's API calls from recorded cases and logs every write."""

    def __init__(self, *names, open_prs=None):
        self.cases = [copy.deepcopy(RECORDED[name]) for name in names]
        # By default every recorded PR run is the head of an open PR.
        self.open_prs = open_prs if open_prs is not None else {
            c["run"]["head_branch"]: c["run"]["head_sha"] for c in self.cases if c["run"]["event"] == "pull_request"
        }
        self.posts = []

    def __call__(self, path, method="GET"):
        if method == "POST":
            self.posts.append(path)
            return None
        match = re.match(r"repos/%s/actions/workflows/(ios|mac)\.yml/runs\?" % REPO, path)
        if match:
            name = {"ios": "iOS", "mac": "Mac"}[match.group(1)]
            return {"workflow_runs": [c["run"] for c in self.cases if c["run"]["name"] == name]}
        match = re.match(r"repos/%s/actions/runs/(\d+)/jobs\?filter=latest" % REPO, path)
        if match:
            return {"jobs": next(c["jobs"] for c in self.cases if c["run"]["id"] == int(match.group(1)))}
        match = re.match(r"repos/%s/check-runs/(\d+)/annotations$" % REPO, path)
        if match:
            return next(c["annotations"][match.group(1)] for c in self.cases if match.group(1) in c["annotations"])
        match = re.match(r"repos/%s/pulls\?state=open&head=waldemarsson%%3A(.+)$" % REPO, path)
        if match:
            sha = self.open_prs.get(match.group(1).replace("%2F", "/"))
            return [{"head": {"sha": sha}}] if sha else []
        raise AssertionError("unexpected API call: %s %s" % (method, path))


def finished_at(case):
    return max(rerun.parse_time(job["completed_at"]) for job in case["jobs"])


def sweep(github, minutes_later=24 * 60):
    now = max(finished_at(c) for c in github.cases) + datetime.timedelta(minutes=minutes_later)
    return rerun.sweep(REPO, now, github)


class NeverAcquired(unittest.TestCase):
    def test_reruns_only_the_job_without_a_runner(self):
        for name, job_id in (
            ("ios_never_acquired_1", 158320002817),
            ("ios_never_acquired_2", 158328199172),
            ("ios_never_acquired_other_pr", 158669090245),
            ("mac_never_acquired", 158844462428),  # its audit job passed
            ("mac_never_acquired_rerun", 158428132131),
        ):
            with self.subTest(name):
                github = FakeGitHub(name)
                lines, errors = sweep(github)
                self.assertEqual(github.posts, ["repos/%s/actions/jobs/%d/rerun" % (REPO, job_id)])
                self.assertEqual((len(lines), errors), (1, []))

    def test_pauses_grow_and_the_fifth_rerun_is_the_last(self):
        for attempt, pause in enumerate((5, 10, 20, 40, 80), start=1):
            with self.subTest(attempt=attempt):
                github = FakeGitHub("ios_never_acquired_1")
                github.cases[0]["run"]["run_attempt"] = attempt
                lines, _ = sweep(github, minutes_later=pause - 1)
                self.assertEqual(github.posts, [])
                self.assertIn("rerun %d of 5 is due at" % attempt, lines[0])
                sweep(github, minutes_later=pause)
                self.assertEqual(len(github.posts), 1)

        github = FakeGitHub("ios_never_acquired_1")
        github.cases[0]["run"]["run_attempt"] = 6
        lines, _ = sweep(github)
        self.assertEqual(github.posts, [])
        self.assertIn("**stop**", lines[0])
        self.assertIn("no runner after 5 reruns", lines[0])


class NeverRerun(unittest.TestCase):
    def assert_ignored(self, github):
        self.assertEqual(sweep(github), ([], []))
        self.assertEqual(github.posts, [])

    def test_job_timeout(self):
        self.assert_ignored(FakeGitHub("job_timeout"))

    def test_test_failure(self):
        self.assert_ignored(FakeGitHub("test_failure"))

    def test_superseded_run(self):
        # On its own, so the annotation has to give it away.
        for name in ("ios_superseded", "mac_superseded", "mac_superseded_audit_done"):
            with self.subTest(name):
                self.assert_ignored(FakeGitHub(name))

    def test_never_acquired_run_with_a_newer_run_on_the_branch(self):
        github = FakeGitHub("ios_superseding", "ios_superseded")
        old = github.cases[1]
        old["run"]["conclusion"] = "failure"
        old["annotations"] = {k: RECORDED["mac_never_acquired"]["annotations"]["158844462428"] for k in old["annotations"]}
        self.assert_ignored(github)
        # The newer run is what stops it.
        del github.cases[0]
        sweep(github)
        self.assertEqual(len(github.posts), 1)

    def test_newer_run_on_another_branch_does_not_count(self):
        github = FakeGitHub("ios_never_acquired_other_pr", "ios_never_acquired_1")
        sweep(github)
        self.assertEqual(len(github.posts), 2)

    def test_closed_pr(self):
        self.assert_ignored(FakeGitHub("ios_never_acquired_1", open_prs={}))

    def test_pr_with_a_newer_commit(self):
        branch = RECORDED["ios_never_acquired_1"]["run"]["head_branch"]
        self.assert_ignored(FakeGitHub("ios_never_acquired_1", open_prs={branch: "f" * 40}))

    def test_another_job_in_the_run_failed(self):
        github = FakeGitHub("mac_never_acquired")
        github.cases[0]["jobs"][0]["conclusion"] = "failure"
        self.assert_ignored(github)

    def test_job_that_ran_steps_or_is_not_macos(self):
        for change in ({"steps": [{"name": "Set up job", "conclusion": "cancelled"}]}, {"labels": ["ubuntu-latest"]}):
            with self.subTest(change):
                github = FakeGitHub("ios_never_acquired_1")
                github.cases[0]["jobs"][0].update(change)
                self.assert_ignored(github)

    def test_running_or_green_run(self):
        for status, conclusion in (("in_progress", None), ("queued", None), ("completed", "success")):
            with self.subTest(status=status):
                github = FakeGitHub("ios_never_acquired_1")
                github.cases[0]["run"].update(status=status, conclusion=conclusion)
                self.assert_ignored(github)


class Main(unittest.TestCase):
    def run_main(self, api):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "summary.md")
            env = {"GITHUB_REPOSITORY": REPO, "GITHUB_STEP_SUMMARY": path}
            out = io.StringIO()
            with mock.patch.dict(os.environ, env), mock.patch.object(rerun, "gh_api", api):
                with contextlib.redirect_stdout(out):
                    code = rerun.main()
            with open(path) as f:
                return code, f.read(), out.getvalue()

    def test_giving_up_is_in_the_job_summary(self):
        github = FakeGitHub("mac_never_acquired")
        github.cases[0]["run"]["run_attempt"] = 6
        code, summary, _ = self.run_main(github)
        self.assertEqual(code, 0)
        self.assertIn("no runner after 5 reruns; rerun it by hand", summary)
        self.assertIn("actions/runs/51408020458", summary)

    def test_an_api_error_fails_the_job_but_not_the_other_reruns(self):
        github = FakeGitHub("ios_never_acquired_1", "mac_never_acquired")

        def flaky(path, method="GET"):
            if "/actions/runs/51254026056/jobs" in path:
                raise RuntimeError("HTTP 502")
            return github(path, method)

        code, summary, out = self.run_main(flaky)
        self.assertEqual(code, 1)
        self.assertIn("::error::HTTP 502", out)
        self.assertIn("**rerun**", summary)
        self.assertEqual(github.posts, ["repos/%s/actions/jobs/158844462428/rerun" % REPO])


if __name__ == "__main__":
    unittest.main()
