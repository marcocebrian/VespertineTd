#!/usr/bin/env python3
"""Decides whether a failed CI run lost a job's runner, and if so runs its failed jobs again (once).

    scripts/ci-rerun-killed.py        (in .github/workflows/ci-rerun-killed.yml; REPO, RUN, ATTEMPT and GH_TOKEN in the environment)

A job whose runner is stopped under it (the laptop's lid closed, the charger came out, the service was restarted) is
marked failed by GitHub, and which of these it says depends on how the machine went:
  - "Process completed with exit code 143." (SIGTERM, 128 + 15): the runner stopped the step. This is the only
    annotation such a job has, and its log ends with "The runner has received a shutdown signal";
  - "The operation was canceled." with the same line in the log;
  - "... lost communication with the server" when the machine just went.
Any of the three is a lost runner. A job that failed for another reason (a test, a build, exit code 1) is not, and is
never run again.

Three things this takes care of, each from a run that stayed red for 15 hours:
  - nothing is read until the run, and every job in it, is completed: the verdict and the logs of a run that is still
    finishing are not the final ones;
  - a log that is not there yet (not found, empty, without the job's own error line) is fetched again before the answer
    is "no"; so is a failed job with no annotations yet;
  - exit code 143 counts on its own. Before, a job was looked at only if it was annotated "The operation was canceled.",
    and the job that was stopped by SIGTERM never was.

Only the standard library; the GitHub API is passed in, so scripts/test-ci-rerun-killed.py runs it with no network.
"""
import json, os, re, sys, time, urllib.error, urllib.request

LOST_MESSAGES = ("lost communication with the server", "The runner has received a shutdown signal")
EXIT_143 = re.compile(r"exit code 143(?!\d)")
CANCELED = "The operation was canceled"
# The labels only the fast Mac carries; a run again keeps the labels the first attempt chose.
ONE_MAC_LABELS = ("vespertine-fast", "vespertine-shared")


class ApiError(Exception):
    def __init__(self, status, what=""):
        super().__init__(f"HTTP {status} {what}".strip())
        self.status = status


class GitHub:
    def __init__(self, repository, token):
        self.repository, self.token = repository, token

    def _request(self, path, method="GET", accept="application/vnd.github+json"):
        request = urllib.request.Request(f"https://api.github.com/repos/{self.repository}/{path}", method=method, headers={
            "Authorization": f"Bearer {self.token}", "Accept": accept, "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "ci-rerun-killed"})
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as error:
            raise ApiError(error.code, path) from None
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            raise ApiError(0, f"{path}: {error}") from None

    def json(self, path, method="GET"):
        body = self._request(path, method)
        return json.loads(body) if body.strip() else {}

    def text(self, path):
        return self._request(path)


def pinned_to_one_mac(job):
    """True for a job that asked for one Mac by name: only that Mac can take it again."""
    return any(label in ONE_MAC_LABELS for label in job.get("labels") or [])


def wait_until_completed(api, repository, run, attempt, timeout=150, interval=5, sleep=time.sleep, clock=time.monotonic):
    """The run's record once it and all its jobs are completed; None if that takes longer than `timeout` seconds."""
    path = f"actions/runs/{run}/attempts/{attempt}"
    deadline = clock() + timeout
    while True:
        try:
            record = api.json(path)
            if record.get("status") == "completed":
                jobs = all_jobs(api, run, attempt)
                if all(job.get("status") == "completed" for job in jobs):
                    return record
        except ApiError as error:
            print(f"  (could not read the run: {error})")
        if clock() + interval > deadline:
            return None
        sleep(interval)


def all_jobs(api, run, attempt):
    jobs, page = [], 1
    while True:
        suffix = "?per_page=100" if page == 1 else f"?per_page=100&page={page}"
        batch = api.json(f"actions/runs/{run}/attempts/{attempt}/jobs{suffix}").get("jobs", [])
        jobs += batch
        if len(batch) < 100:
            return jobs
        page += 1


def annotation_messages(api, job_id, sleep, attempts, delay):
    """The messages on a job's check run. A failed job always has at least one; an empty answer is read again."""
    for number in range(attempts):
        try:
            found = api.json(f"check-runs/{job_id}/annotations?per_page=100")
            messages = [str(item.get("message") or "") for item in found]
            if messages:
                return messages
        except ApiError:
            pass
        if number < attempts - 1:
            sleep(delay)
    return []


def log_text(api, job_id, sleep, attempts, delay):
    """The job's log once it is complete (it holds the job's own "##[error]" line); None if it never is."""
    for number in range(attempts):
        try:
            text = api.text(f"actions/jobs/{job_id}/logs")
            if "##[error]" in text:
                return text
        except ApiError:
            pass
        if number < attempts - 1:
            sleep(delay)
    return None


def runner_lost_jobs(api, repository, jobs, sleep=time.sleep, attempts=4, delay=10):
    """The ids of the failed jobs whose runner went away."""
    lost = []
    for job in jobs:
        if job.get("conclusion") != "failure":
            continue
        job_id = job["id"]
        messages = annotation_messages(api, job_id, sleep, attempts, delay)
        why = None
        for message in messages:
            if any(text in message for text in LOST_MESSAGES):
                why = "its runner went away (" + ("lost communication" if "lost communication" in message else "shutdown signal") + ")"
            elif EXIT_143.search(message):
                why = "its runner stopped it (exit code 143, SIGTERM)"
        if why is None and any(CANCELED in message for message in messages):
            log = log_text(api, job_id, sleep, attempts, delay)
            if log is not None and any(text in log for text in LOST_MESSAGES):
                why = "its runner went away (shutdown signal, from the log)"
        if why:
            print(f"job {job_id} ({job.get('name', '')}): {why}")
            if pinned_to_one_mac(job):
                print(f"  note: it asked for one Mac by name ({', '.join(job.get('labels') or [])}); "
                      "run again it waits for that Mac to come back.")
            lost.append(job_id)
        else:
            print(f"job {job_id} ({job.get('name', '')}): failed for another reason")
    return lost


def decide_and_rerun(api, repository, run, attempt, sleep=time.sleep, clock=time.monotonic, attempts=4, delay=10,
                     timeout=150, interval=5):
    """"rerun", "left" (nothing to run again) or "timeout" (the run never completed, so nothing was decided)."""
    if int(attempt) != 1:
        print(f"Run {run} attempt {attempt}: a run is run again once. Left as it is.")
        return "left"
    record = wait_until_completed(api, repository, run, attempt, timeout, interval, sleep, clock)
    if record is None:
        print(f"Run {run}: not completed after {timeout} s. Nothing decided; left as it is.")
        return "timeout"
    if record.get("conclusion") != "failure":
        print(f"Run {run}: ended {record.get('conclusion')}. Left as it is.")
        return "left"
    lost = runner_lost_jobs(api, repository, all_jobs(api, run, attempt), sleep, attempts, delay)
    if not lost:
        print(f"Run {run}: no job lost its runner. Left as it is.")
        return "left"
    api.json(f"actions/runs/{run}/rerun-failed-jobs", method="POST")
    print(f"Run {run}: failed jobs started again.")
    return "rerun"


def main():
    repository, run = os.environ["REPO"], os.environ["RUN"]
    attempt = os.environ.get("ATTEMPT", "1")
    outcome = decide_and_rerun(GitHub(repository, os.environ["GH_TOKEN"]), repository, run, attempt)
    # A run that never completed is an error to look at, not a quiet "no".
    return 1 if outcome == "timeout" else 0


if __name__ == "__main__":
    sys.exit(main())
