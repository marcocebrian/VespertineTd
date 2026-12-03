#!/usr/bin/env python3
"""Tests for scripts/ci-rerun-killed.py, which decides whether a failed CI run lost a job's runner.

    python3 scripts/test-ci-rerun-killed.py

The rules they pin: a job killed by SIGTERM (exit code 143, "The runner has received a shutdown signal", "lost
communication with the server") is a lost runner, and one that failed for any other reason is not; nothing is decided
until the run (and each of its jobs) is completed, and a log that is not there yet is fetched again before the answer
is "no"; a run is run again at most once. No network: the GitHub API is a fake.
CI runs this on every change (Linux).
"""
import importlib.util, os, sys, unittest

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("ci_rerun", os.path.join(HERE, "ci-rerun-killed.py"))
rerun = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rerun)

SIGNAL_LOG = ("2026-12-02T03:06:32.0Z ##[error]Process completed with exit code 143.\n"
              "2026-12-02T03:06:32.0Z ##[error]The runner has received a shutdown signal. This can happen when the "
              "runner service is stopped, or a manually started runner is canceled.\n")
TEST_FAILURE_LOG = "2026-12-02T03:06:32.0Z ✘ Test x failed\n2026-12-02T03:06:32.0Z ##[error]Process completed with exit code 1.\n"


class Seq:
    def __init__(self, *items):
        self.items = items


class FakeApi:
    """Answers by path. A Seq is taken one entry per call (the last one repeats); an Exception is raised."""

    def __init__(self, answers):
        self.answers = {key: (list(v.items) if isinstance(v, Seq) else [v]) for key, v in answers.items()}
        self.calls = []

    def _next(self, path):
        self.calls.append(path)
        queue = self.answers.get(path)
        if queue is None:  # a query string the test did not spell out
            queue = self.answers.get(path.split("?")[0])
        if queue is None:
            raise rerun.ApiError(404, path)
        value = queue.pop(0) if len(queue) > 1 else queue[0]
        if isinstance(value, Exception):
            raise value
        return value

    def json(self, path, method="GET"):
        return self._next(("POST " if method == "POST" else "") + path)

    def text(self, path):
        return self._next(path)


def job(id, conclusion="failure", status="completed", name="Engine (macOS)", labels=("self-hosted", "macOS", "vespertine-fast")):
    return {"id": id, "name": name, "status": status, "conclusion": conclusion, "labels": list(labels)}


def annotations(*messages):
    return [{"message": m} for m in messages]


class NoSleep:
    def __init__(self):
        self.slept = []
        self.now = 0.0

    def sleep(self, seconds):
        self.slept.append(seconds)
        self.now += seconds

    def clock(self):
        return self.now


def decide(api, jobs, wait=None):
    pause = wait or NoSleep()
    return rerun.runner_lost_jobs(api, "o/r", jobs, sleep=pause.sleep, attempts=3, delay=5)


class AJobKilledBySigterm(unittest.TestCase):
    def test_exit_code_143_alone_is_a_lost_runner(self):
        """The case that stayed red for 15 hours: the only annotation was "Process completed with exit code 143."."""
        api = FakeApi({"check-runs/1/annotations": annotations("Process completed with exit code 143."),
                       "actions/jobs/1/logs": SIGNAL_LOG})
        self.assertEqual(decide(api, [job(1)]), [1])

    def test_exit_code_143_with_no_log_still_counts(self):
        api = FakeApi({"check-runs/1/annotations": annotations("Process completed with exit code 143."),
                       "actions/jobs/1/logs": rerun.ApiError(404, "logs")})
        self.assertEqual(decide(api, [job(1)]), [1])

    def test_shutdown_signal_in_the_annotation(self):
        api = FakeApi({"check-runs/1/annotations": annotations("The runner has received a shutdown signal.")})
        self.assertEqual(decide(api, [job(1)]), [1])

    def test_lost_communication(self):
        api = FakeApi({"check-runs/1/annotations": annotations(
            "The self-hosted runner: mac-fast lost communication with the server. Verify the machine is running and has a healthy network connection.")})
        self.assertEqual(decide(api, [job(1)]), [1])

    def test_canceled_operation_is_read_from_the_log(self):
        api = FakeApi({"check-runs/1/annotations": annotations("The operation was canceled."),
                       "actions/jobs/1/logs": SIGNAL_LOG})
        self.assertEqual(decide(api, [job(1)]), [1])


class AJobThatReallyFailed(unittest.TestCase):
    def test_exit_code_1_is_left_alone(self):
        api = FakeApi({"check-runs/1/annotations": annotations("Process completed with exit code 1."),
                       "actions/jobs/1/logs": TEST_FAILURE_LOG})
        self.assertEqual(decide(api, [job(1)]), [])

    def test_exit_code_1430_is_not_143(self):
        api = FakeApi({"check-runs/1/annotations": annotations("Process completed with exit code 1430."),
                       "actions/jobs/1/logs": TEST_FAILURE_LOG})
        self.assertEqual(decide(api, [job(1)]), [])

    def test_a_canceled_operation_without_the_signal_is_left_alone(self):
        api = FakeApi({"check-runs/1/annotations": annotations("The operation was canceled."),
                       "actions/jobs/1/logs": TEST_FAILURE_LOG})
        self.assertEqual(decide(api, [job(1)]), [])

    def test_only_failed_jobs_are_looked_at(self):
        api = FakeApi({"check-runs/2/annotations": annotations("Process completed with exit code 143.")})
        self.assertEqual(decide(api, [job(1, "success"), job(2, "skipped"), job(3, "cancelled")]), [])
        self.assertEqual(api.calls, [])

    def test_several_jobs_only_the_lost_ones_are_named(self):
        api = FakeApi({"check-runs/1/annotations": annotations("Process completed with exit code 1."),
                       "actions/jobs/1/logs": TEST_FAILURE_LOG,
                       "check-runs/2/annotations": annotations("Process completed with exit code 143."),
                       "actions/jobs/2/logs": SIGNAL_LOG})
        self.assertEqual(decide(api, [job(1), job(2)]), [2])


class ALogThatIsNotThereYet(unittest.TestCase):
    def test_the_log_is_fetched_again_until_it_is_complete(self):
        """An incomplete log (not there, empty, or without the job's own ##[error] line) is not an answer."""
        api = FakeApi({"check-runs/1/annotations": annotations("The operation was canceled."),
                       "actions/jobs/1/logs": Seq(rerun.ApiError(404, "logs"), "", "2026-12-02T03:06:30Z still running\n", SIGNAL_LOG)})
        pause = NoSleep()
        self.assertEqual(rerun.runner_lost_jobs(api, "o/r", [job(1)], sleep=pause.sleep, attempts=4, delay=5), [1])
        self.assertEqual(pause.slept, [5, 5, 5])

    def test_an_annotation_that_is_not_there_yet_is_read_again(self):
        api = FakeApi({"check-runs/1/annotations": Seq([], [], annotations("Process completed with exit code 143.")),
                       "actions/jobs/1/logs": SIGNAL_LOG})
        self.assertEqual(decide(api, [job(1)]), [1])

    def test_gives_up_after_the_attempts_and_says_no(self):
        api = FakeApi({"check-runs/1/annotations": annotations("The operation was canceled."),
                       "actions/jobs/1/logs": rerun.ApiError(404, "logs")})
        pause = NoSleep()
        self.assertEqual(rerun.runner_lost_jobs(api, "o/r", [job(1)], sleep=pause.sleep, attempts=3, delay=5), [])
        self.assertEqual(pause.slept, [5, 5])


class WaitingForTheRun(unittest.TestCase):
    PATH = "actions/runs/9/attempts/1"

    def test_returns_at_once_when_the_run_and_its_jobs_are_completed(self):
        api = FakeApi({self.PATH: {"status": "completed", "conclusion": "failure"},
                       self.PATH + "/jobs?per_page=100": {"jobs": [job(1)]}})
        pause = NoSleep()
        result = rerun.wait_until_completed(api, "o/r", 9, 1, timeout=60, interval=5, sleep=pause.sleep, clock=pause.clock)
        self.assertEqual(result["conclusion"], "failure")
        self.assertEqual(pause.slept, [])

    def test_waits_while_the_run_is_in_progress(self):
        api = FakeApi({self.PATH: Seq({"status": "in_progress", "conclusion": None}, {"status": "in_progress", "conclusion": None},
                                   {"status": "completed", "conclusion": "failure"}),
                       self.PATH + "/jobs?per_page=100": {"jobs": [job(1)]}})
        pause = NoSleep()
        result = rerun.wait_until_completed(api, "o/r", 9, 1, timeout=60, interval=5, sleep=pause.sleep, clock=pause.clock)
        self.assertEqual(result["status"], "completed")
        self.assertEqual(pause.slept, [5, 5])

    def test_waits_while_a_job_is_still_running(self):
        """The run can read completed a moment before a job's own record does."""
        api = FakeApi({self.PATH: {"status": "completed", "conclusion": "failure"},
                       self.PATH + "/jobs?per_page=100": Seq({"jobs": [job(1, None, "in_progress")]}, {"jobs": [job(1)]})})
        pause = NoSleep()
        self.assertIsNotNone(rerun.wait_until_completed(api, "o/r", 9, 1, timeout=60, interval=5, sleep=pause.sleep, clock=pause.clock))
        self.assertEqual(pause.slept, [5])

    def test_times_out(self):
        api = FakeApi({self.PATH: {"status": "in_progress", "conclusion": None}})
        pause = NoSleep()
        self.assertIsNone(rerun.wait_until_completed(api, "o/r", 9, 1, timeout=20, interval=5, sleep=pause.sleep, clock=pause.clock))
        self.assertLessEqual(sum(pause.slept), 20)


class TheWholeDecision(unittest.TestCase):
    def api(self, annotation, log, conclusion="failure"):
        return FakeApi({"actions/runs/9/attempts/1": {"status": "completed", "conclusion": conclusion},
                        "actions/runs/9/attempts/1/jobs?per_page=100": {"jobs": [job(1), job(2, "success", name="App")]},
                        "check-runs/1/annotations": annotations(annotation), "actions/jobs/1/logs": log,
                        "POST actions/runs/9/rerun-failed-jobs": {}})

    def run_main(self, api):
        pause = NoSleep()
        return rerun.decide_and_rerun(api, "o/r", 9, 1, sleep=pause.sleep, clock=pause.clock, attempts=3, delay=5, timeout=60, interval=5)

    def test_runs_the_failed_jobs_again_once(self):
        api = self.api("Process completed with exit code 143.", SIGNAL_LOG)
        self.assertEqual(self.run_main(api), "rerun")
        self.assertEqual(api.calls.count("POST actions/runs/9/rerun-failed-jobs"), 1)

    def test_a_real_failure_is_left_alone(self):
        api = self.api("Process completed with exit code 1.", TEST_FAILURE_LOG)
        self.assertEqual(self.run_main(api), "left")
        self.assertNotIn("POST actions/runs/9/rerun-failed-jobs", api.calls)

    def test_a_run_that_did_not_fail_is_left_alone(self):
        api = self.api("Process completed with exit code 143.", SIGNAL_LOG, conclusion="success")
        self.assertEqual(self.run_main(api), "left")
        self.assertNotIn("POST actions/runs/9/rerun-failed-jobs", api.calls)

    def test_a_second_attempt_is_never_run_again(self):
        api = self.api("Process completed with exit code 143.", SIGNAL_LOG)
        pause = NoSleep()
        result = rerun.decide_and_rerun(api, "o/r", 9, 2, sleep=pause.sleep, clock=pause.clock, attempts=3, delay=5, timeout=60, interval=5)
        self.assertEqual(result, "left")
        self.assertNotIn("POST actions/runs/9/rerun-failed-jobs", api.calls)

    def test_a_run_that_never_completes_is_reported_not_guessed(self):
        api = FakeApi({"actions/runs/9/attempts/1": {"status": "in_progress", "conclusion": None}})
        self.assertEqual(self.run_main(api), "timeout")


class ThePinnedMac(unittest.TestCase):
    def test_a_job_that_asked_for_the_fast_mac_is_named(self):
        """A run again keeps the labels the first attempt chose; only the fast Mac carries vespertine-fast."""
        self.assertTrue(rerun.pinned_to_one_mac(job(1)))
        self.assertFalse(rerun.pinned_to_one_mac(job(2, labels=("self-hosted", "macOS", "vespertine"))))
        self.assertFalse(rerun.pinned_to_one_mac(job(3, labels=("macos-26",))))


if __name__ == "__main__":
    unittest.main()
