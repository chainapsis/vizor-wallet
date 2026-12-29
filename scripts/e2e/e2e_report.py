"""Durable first-attempt reporting for the regular and Ironwood suites."""
from contextlib import contextmanager
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import tempfile
import time
import uuid


def write_report(path: Path, rendered: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False)
    try:
        with tmp:
            tmp.write(rendered + "\n")
        Path(tmp.name).replace(path)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def _now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def _failure(error):
    # Do not persist subprocess arguments (which can include wallet inputs)
    # or multi-line wallet log tails in the report.
    if isinstance(error, subprocess.TimeoutExpired):
        return "timed_out", f"Command timed out after {error.timeout}s"
    if isinstance(error, subprocess.CalledProcessError):
        return "failed", f"Command exited with status {error.returncode}"
    if isinstance(error, KeyboardInterrupt):
        return "interrupted", "KeyboardInterrupt"
    status = "timed_out" if isinstance(error, TimeoutError) else "failed"
    return status, (str(error).strip() or type(error).__name__).splitlines()[0]


class SuiteReport:
    """Keep cases backward-compatible: only attempted cases appear in cases."""

    def __init__(self, root, mode, backends, scenarios, *, include=None):
        self.mode = mode
        self.run_id = uuid.uuid4().hex
        self.directory = root / ".regtest-logs" / f"suite-{mode}-{self.run_id}"
        self.directory.mkdir(mode=0o700, parents=True)
        self.path = self.directory / "report.json"
        self.cases = []
        self.pending = [
            {"backend": backend, "scenario": name}
            for backend in backends for name in scenarios
            if include is None or include(backend, name)
        ]
        self.report = {
            "mode": mode, "run_id": self.run_id, "status": "not_run",
            "planned_count": len(self.pending), "not_run": self.pending, "cases": self.cases,
        }
        self.current = self.report
        self.save()

    def save(self):
        write_report(self.path, json.dumps(self.report, indent=2))

    def stage(self, name, **details):
        self.current["stage"] = {"name": name, "started_at": _now(), **details}
        self.save()

    def record_failure(self, error):
        """Persist failure before potentially slow chain teardown."""
        self._failed(self.current, error)
        self.save()

    def _failed(self, entry, error):
        status, message = _failure(error)
        if entry.get("status") == "running":
            entry.update(status=status, error=message)
        if "first_failure" not in self.report:
            self.report["first_failure"] = {
                "at": _now(),
                **{k: entry[k] for k in ("backend", "scenario", "stage", "status", "error") if k in entry},
            }

    @contextmanager
    def running(self):
        started = time.monotonic()
        self.report.update(status="running", started_at=_now())
        self.stage("setup")
        try:
            yield
            if self.pending or not self.cases:
                raise RuntimeError("Suite finished without executing its complete plan")
            self.report["status"] = "failed" if "first_failure" in self.report else "passed"
        except BaseException as exc:
            self._failed(self.report, exc)
            raise
        finally:
            self.report["suite_total_s"] = round(time.monotonic() - started, 3)
            self.save()

    @contextmanager
    def case(self, backend, scenario, *, with_chain=True, **metadata):
        if not self.pending or self.pending[0] != {"backend": backend, "scenario": scenario}:
            raise RuntimeError(f"Unexpected or repeated case: {backend} {scenario}")
        directory = self.directory / f"{backend}-{scenario.replace('.', '_')}"
        entry = self.pending.pop(0)
        if with_chain:
            entry["compose_project"] = f"vizor-{self.run_id}-{len(self.cases) + 1}"
        entry.update(log_dir=str(directory), timings={},
                     status="running", started_at=_now(), **metadata)
        self.cases.append(entry)
        self.report.pop("stage", None)
        self.current = entry
        started = time.monotonic()
        try:
            print(f"[{self.mode}] running {scenario} on {backend} ({directory})", flush=True)
            self.stage("chain_setup" if with_chain else "case_setup")
            directory.mkdir(mode=0o700)
            yield directory, entry
        except BaseException as exc:
            self._failed(entry, exc)
            raise
        else:
            entry["status"] = "passed"
        finally:
            self.current = self.report
            timings = entry["timings"]
            timings["case_total_s"] = round(time.monotonic() - started, 3)
            self.save()
            print(f"[{self.mode}] {entry['status'].upper()} {scenario} ({backend}) "
                  + " ".join(f"{key}={value}s" for key, value in timings.items()), flush=True)
