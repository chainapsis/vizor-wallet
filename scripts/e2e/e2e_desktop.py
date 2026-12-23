"""Launch a prebuilt Flutter desktop debug executable and its integration driver."""

from contextlib import contextmanager, suppress
import os
from pathlib import Path
from queue import Empty, Queue
import re
import signal
import subprocess
import threading
import time
from typing import TextIO


# Match Flutter's DesktopDevice debug switches. The driver resumes the isolate.
_SWITCHES = (
    "enable-dart-profiling=true",
    "enable-checked-mode=true",
    "verify-entry-points=true",
    "start-paused=true",
)
_SERVICE = re.compile(
    r"The Dart VM service is listening on (http://127\.0\.0\.1:([0-9]{1,5})/[A-Za-z0-9_-]+=*/)$"
)
_URL = re.compile(r"(?:https?|wss?)://\S+")


def run_desktop(
    app_command: list[str], driver_command: list[str], *,
    cwd: Path, env: dict[str, str], log: TextIO, timeout: float,
) -> int:
    """Keep both process groups under one deadline, including VM discovery."""
    deadline = time.monotonic() + timeout
    events = Queue()
    log_lock = threading.Lock()

    def forward(process, is_app):
        try:
            with process.stdout as stream:
                for line in stream:
                    # The VM auth code appears in both app and driver output.
                    with log_lock:
                        log.write(_URL.sub("<url>", line))
                        log.flush()
                    if is_app and (match := _SERVICE.search(line.rstrip())):
                        if 0 < int(match[2]) <= 65535:
                            events.put(("ready", match[1]))
        except Exception as error:
            events.put(("error", error))
        finally:
            events.put(("app" if is_app else "driver", None))

    @contextmanager
    def launch(command, child_env, *, is_app):
        process = subprocess.Popen(
            command, cwd=cwd, env=child_env, start_new_session=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
        )
        reader = threading.Thread(target=forward, args=(process, is_app), daemon=True)
        try:
            reader.start()
            yield process
        finally:
            # FVM may have a Dart child. Only signal this launch's private group.
            if process.poll() is None:
                with suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGTERM)
                    try:
                        process.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        os.killpg(process.pid, signal.SIGKILL)
            process.wait()
            reader.join(timeout=2)
            if reader.is_alive():
                with suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGKILL)
                reader.join(timeout=2)
                raise RuntimeError("Desktop output stream did not close")

    def next_event(expected, until):
        try:
            kind, value = events.get(timeout=max(0, until - time.monotonic()))
        except Empty:
            target = "Dart VM service" if expected == "ready" else "integration driver"
            raise TimeoutError(f"Timed out waiting for {target}") from None
        if kind == "error":
            raise value
        if kind == "app":
            raise RuntimeError("Desktop app exited before the driver finished")
        if kind != expected:
            raise RuntimeError("Unexpected second Dart VM service")
        return value

    app_env = {**env, "FLUTTER_ENGINE_SWITCHES": str(len(_SWITCHES))}
    app_env.pop("VM_SERVICE_URL", None)
    app_env.update({f"FLUTTER_ENGINE_SWITCH_{i}": flag for i, flag in enumerate(_SWITCHES, 1)})
    with launch(app_command, app_env, is_app=True) as app:
        uri = next_event("ready", min(deadline, time.monotonic() + 30))
        with launch(driver_command, {**env, "VM_SERVICE_URL": uri}, is_app=False) as driver:
            next_event("driver", deadline)
            status = driver.wait(timeout=max(0, deadline - time.monotonic()))
            if app.poll() is not None:
                raise RuntimeError("Desktop app exited during the test")
            return status
