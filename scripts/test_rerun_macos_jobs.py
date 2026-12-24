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

    def __init__(self, *names, open_prs=None, branches=("main",)):
        self.cases = [copy.deepcopy(RECORDED[name]) for name in names]
        # By default every recorded PR run is the head of an open PR.
        self.open_prs = open_prs if open_prs is not None else {
            c["run"]["head_branch"]: c["run"]["head_sha"] for c in self.cases if c["run"]["event"] == "pull_request"
        }
        self.branches = branches
        self.state = "active"
        self.posts = []

    def case(self, run_id):
        return next(c for c in self.cases if c["run"]["id"] == int(run_id))

    def __call__(self, path, method="GET"):
        if method == "POST":
            self.posts.append(path)
            return None
        match = re.match(r"repos/%s/actions/workflows/(ios|mac)\.yml/runs\?" % REPO, path)
        if match:
            name = {"ios": "iOS", "mac": "Mac"}[match.group(1)]
            return {"workflow_runs": [copy.deepcopy(c["run"]) for c in self.cases if c["run"]["name"] == name]}
        match = re.match(r"repos/%s/actions/workflows/(\d+)/runs\?per_page=100&branch=(.+)$" % REPO, path)
        if match:
            key = int(match.group(1)), match.group(2).replace("%2F", "/")
            return {"workflow_runs": [
                copy.deepcopy(c["run"]) for c in self.cases if (c["run"]["workflow_id"], c["run"]["head_branch"]) == key
            ]}
        if path == "repos/%s/actions/workflows/rerun-macos-jobs.yml" % REPO:
            return {"state": self.state}
        match = re.match(r"repos/%s/actions/runs/(\d+)$" % REPO, path)
        if match:
            return copy.deepcopy(self.case(match.group(1))["run"])
        match = re.match(r"repos/%s/actions/runs/(\d+)/jobs\?filter=latest" % REPO, path)
        if match:
            return {"jobs": copy.deepcopy(self.case(match.group(1))["jobs"])}
        match = re.match(r"repos/%s/git/matching-refs/heads/(.+)$" % REPO, path)
        if match:
            return [{"ref": "refs/heads/" + b} for b in self.branches if b.startswith(match.group(1))]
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

    def test_deleted_branch(self):
        # Refs match by prefix, so a longer name must not count.
        self.assert_ignored(FakeGitHub("mac_never_acquired", branches=("main-2",)))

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


class LiveGitHub(FakeGitHub):
    """A clock, and a GitHub where a rerun starts a new attempt that ends after 15 minutes.

    outcomes holds the result of each rerun; when it runs out, there is no runner. events maps a
    minute to something that happens then, while the watcher sleeps.
    """

    def __init__(self, name, outcomes=(), events=None):
        super().__init__(name)
        self.only = self.cases[0]
        self.run = self.only["run"]
        self.start = self.now = finished_at(self.only)
        self.outcomes = list(outcomes)
        self.events = dict(events or {})
        self.ends = None
        self.reruns = []  # (minute, attempt that was rerun)

    def minute(self):
        return (self.now - self.start).total_seconds() / 60

    def __call__(self, path, method="GET"):
        if method == "POST":
            # What GitHub does: 403 while the run is in progress.
            if self.run["status"] != "completed":
                raise RuntimeError("HTTP 403: already running")
            self.reruns.append((self.minute(), self.run["run_attempt"]))
            self.run.update(status="queued", conclusion=None, run_attempt=self.run["run_attempt"] + 1)
            self.ends = self.now + datetime.timedelta(minutes=15)
        return super().__call__(path, method)

    def finish_attempt(self):
        outcome = self.outcomes.pop(0) if self.outcomes else "cancelled"
        self.run.update(status="completed", conclusion="failure" if outcome == "cancelled" else outcome)
        for job in self.only["jobs"]:
            if job["labels"] == ["xcode-27"]:
                job.update(conclusion=outcome, completed_at=self.now.strftime("%Y-%m-%dT%H:%M:%SZ"))
        self.ends = None

    def sleep(self, seconds):
        wake = self.now + datetime.timedelta(seconds=seconds)
        while True:
            due = [self.start + datetime.timedelta(minutes=m) for m in self.events] + ([self.ends] if self.ends else [])
            if not due or min(due) > wake:
                break
            self.now = max(self.now, min(due))
            if self.now == self.ends:
                self.finish_attempt()
            else:
                self.events.pop(self.minute())()
        self.now = max(self.now, wake)

    def watch(self, api=None):
        with contextlib.redirect_stdout(io.StringIO()):
            return rerun.watch(REPO, self.run["id"], lambda: self.now, self.sleep, api or self)

    def sweep(self):
        return rerun.sweep(REPO, self.now, self)


# Pauses of 5, 10, 20, 40 and 80 minutes, with a 15-minute wait for a runner after each rerun.
ALL_RERUNS = [(5, 1), (30, 2), (65, 3), (120, 4), (215, 5)]


class Watch(unittest.TestCase):
    def test_reruns_five_times_without_another_event(self):
        for name in ("ios_never_acquired_1", "mac_never_acquired"):
            with self.subTest(name):
                github = LiveGitHub(name)
                lines, errors = github.watch()
                self.assertEqual(github.reruns, ALL_RERUNS)
                self.assertEqual((len(lines), errors), (6, []))
                self.assertIn("no runner after 5 reruns", lines[-1])
                self.assertLess(github.minute(), 4 * 60)

    def test_ends_when_a_rerun_gets_a_runner(self):
        for outcome in ("success", "failure"):
            with self.subTest(outcome):
                github = LiveGitHub("ios_never_acquired_1", outcomes=["cancelled", outcome])
                github.watch()
                self.assertEqual(github.reruns, ALL_RERUNS[:2])
                self.assertLessEqual(github.minute(), 50)

    def test_ends_at_once_when_a_runner_was_not_the_problem(self):
        for name in ("job_timeout", "test_failure", "ios_superseded", "mac_superseded"):
            with self.subTest(name):
                github = LiveGitHub(name)
                github.watch()
                self.assertEqual((github.reruns, github.minute()), ([], 0))

    def test_a_change_during_a_wait_stops_it(self):
        def newer_run(github):
            github.cases.insert(0, copy.deepcopy(github.only))
            github.cases[0]["run"].update(id=1, run_number=github.run["run_number"] + 1)

        for name, change in (
            ("ios_never_acquired_1", lambda g: g.open_prs.clear()),
            ("ios_never_acquired_1", lambda g: g.open_prs.update({g.run["head_branch"]: "f" * 40})),
            ("mac_never_acquired", lambda g: setattr(g, "branches", ())),
            ("mac_never_acquired", newer_run),
            ("mac_never_acquired", lambda g: setattr(g, "state", "disabled_manually")),  # the off switch
        ):
            with self.subTest(name):
                github = LiveGitHub(name)
                github.events[46] = lambda: change(github)  # the third pause runs from 45 to 65
                _, errors = github.watch()
                self.assertEqual((github.reruns, errors), (ALL_RERUNS[:2], []))
                self.assertLessEqual(github.minute(), 51)

    def test_timer_during_every_wait(self):
        # Every minute, so also while an attempt runs, just before a rerun is due and when it is due.
        github = LiveGitHub("ios_never_acquired_1")
        github.events = {minute: github.sweep for minute in range(1, 400)}
        github.watch()
        self.assertEqual(github.reruns, ALL_RERUNS)

    def test_timer_takes_over_from_a_dead_watcher(self):
        github = LiveGitHub("ios_never_acquired_1")
        github.events = {minute: github.sweep for minute in range(7, 1000, 10)}
        github.sleep(1000 * 60)
        self.assertEqual([attempt for _, attempt in github.reruns], [1, 2, 3, 4, 5])

    def test_second_event_for_the_same_run(self):
        # The concurrency group makes it wait for the first watcher, but overlapping is harmless too.
        github = LiveGitHub("ios_never_acquired_1")
        github.events[31] = github.watch
        github.watch()
        github.watch()
        self.assertEqual(github.reruns, ALL_RERUNS)

    def test_run_that_moves_on_while_it_is_being_judged(self):
        for attempt_ended in (False, True):
            with self.subTest(attempt_ended=attempt_ended):
                github = LiveGitHub("ios_never_acquired_1")
                github.now += datetime.timedelta(minutes=5)

                def api(path, method="GET"):
                    answer = github(path, method)
                    if "/pulls?" in path:  # the last read before the decision
                        github(("repos/%s/actions/jobs/158320002817/rerun" % REPO), "POST")
                        if attempt_ended:
                            github.finish_attempt()
                    return answer

                self.assertEqual(rerun.sweep(REPO, github.now, api), ([], []))
                self.assertEqual(github.reruns, [(5, 1)])

    def test_api_errors(self):
        github = LiveGitHub("ios_never_acquired_1")

        def outage(start, end):
            def api(path, method="GET"):
                if start <= github.minute() < end:
                    raise RuntimeError("HTTP 502")
                return github(path, method)
            return api

        _, errors = github.watch(outage(20, 50))
        self.assertEqual(([attempt for _, attempt in github.reruns], errors), ([1, 2, 3, 4, 5], []))

        # Only errors in a row count: here every other look at the run fails.
        github, looks = LiveGitHub("ios_never_acquired_1"), []

        def flaky(path, method="GET"):
            if path.endswith("/rerun-macos-jobs.yml"):
                looks.append(path)
                if len(looks) % 2:
                    raise RuntimeError("HTTP 502")
            return github(path, method)

        _, errors = github.watch(flaky)
        self.assertGreater(len(looks), 2 * rerun.MAX_ERRORS)
        self.assertEqual(([attempt for _, attempt in github.reruns], errors), ([1, 2, 3, 4, 5], []))

        github = LiveGitHub("ios_never_acquired_1")
        _, errors = github.watch(outage(0, 10000))
        self.assertEqual((github.minute(), errors), (60, ["HTTP 502"]))


class Main(unittest.TestCase):
    def test_follows_the_run_from_the_event(self):
        for run_id, expected in (("51254026056", ("watch", 51254026056)), ("", ("sweep",))):
            with self.subTest(run_id=run_id):
                calls = []
                env = {"GITHUB_REPOSITORY": REPO, "GITHUB_STEP_SUMMARY": "", "WATCH_RUN_ID": run_id}
                with mock.patch.dict(os.environ, env), contextlib.redirect_stdout(io.StringIO()), \
                        mock.patch.object(rerun, "watch", lambda repo, run, *_: calls.append(("watch", run)) or ([], [])), \
                        mock.patch.object(rerun, "sweep", lambda *_: calls.append(("sweep",)) or ([], [])):
                    self.assertEqual(rerun.main(), 0)
                self.assertEqual(calls, [expected])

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
