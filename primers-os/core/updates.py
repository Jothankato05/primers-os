"""
PRIMERS OS — updates of PRIMERS OS itself on installed PCs.

The PRIMERS layer is one Debian package (``primers-os``) served from a
signed apt source, and Ubuntu's unattended-upgrades installs it, like
Ubuntu's own security updates. This module holds what PRIMERS adds:

* the channel: ``stable`` for every PC, ``pilot`` for the lab that gets each
  update first (``primers-updates channel``);
* the pause: no background updates for a number of days, before an exam day
  (``primers-updates pause``), and it always ends by itself;
* waiting for an update in progress before an exam starts
  (:func:`hold_packages`), used by Exam Mode;
* the version this PC runs, for ``primers-updates status`` and primers-fleet.

Whether an update may run now is decided by /usr/lib/primers/updates-allowed,
which the daily timers and apt ask. Decisions: docs/decisions/0009-updates.md.
"""

import contextlib
import fcntl
import functools
import os
import re
import signal
import subprocess
import time
from dataclasses import dataclass
from typing import Callable, Dict, Iterable, Iterator, Optional, Sequence

PACKAGE = "primers-os"
CHANNELS = ("stable", "pilot")
DEFAULT_PAUSE_DAYS = 7
MAX_PAUSE_DAYS = 30             # a forgotten pause must not leave a PC without updates
DAY = 86400
DPKG_LOCK = "/var/lib/dpkg/lock-frontend"
UPDATER_PID = "/run/unattended-upgrades.pid"
_VERSION = re.compile(r"[0-9][A-Za-z0-9.+~:-]*")


class UpdatesError(Exception):
    """Something about updates was refused or failed; the message says why."""


class Busy(UpdatesError):
    """An update is being installed and didn't finish in time."""


@dataclass
class UpdatePaths:
    conf: str = "/etc/primers/updates.conf"             # the channel, when it isn't stable
    paused: str = "/var/lib/primers/updates-paused"     # when the pause ends (Unix time)
    marker: str = "/var/lib/primers/updating"           # an update began and hasn't finished
    key: str = "/usr/share/keyrings/primers-updates.asc"
    url: str = "/usr/share/primers/updates-url"
    source: str = "/etc/apt/sources.list.d/primers.list"
    exam: str = "/etc/primers/exam.conf"


def _default_run(argv: Sequence[str]) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(list(argv), capture_output=True, text=True, timeout=30,
                              env={**os.environ, "LC_ALL": "C"})
    except (OSError, subprocess.TimeoutExpired) as e:
        return subprocess.CompletedProcess(list(argv), 1, "", str(e))


def _write(path: str, text: str) -> None:
    """Replace a small file: a power cut leaves the old or the new one."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.new"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
        f.flush()
        os.fchmod(f.fileno(), 0o644)
        os.fsync(f.fileno())
    os.replace(tmp, path)


def _read(path: str) -> str:
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def newest(versions: Iterable[str]) -> str:
    """The highest of some package versions (dpkg's order: 1.0~rc4 < 1.0), '' for none."""
    known = [v for v in versions if isinstance(v, str) and _VERSION.fullmatch(v)]

    def order(a: str, b: str) -> int:
        if a == b:
            return 0
        r = _default_run(["dpkg", "--compare-versions", a, "lt", b])
        return -1 if r.returncode == 0 else 1
    return max(known, key=functools.cmp_to_key(order)) if known else ""


class Updates:
    def __init__(self, paths: Optional[UpdatePaths] = None,
                 run: Callable[[Sequence[str]], subprocess.CompletedProcess] = _default_run,
                 clock: Callable[[], float] = time.time):
        self.paths = paths or UpdatePaths()
        self.run = run
        self.clock = clock

    # ---------------- what this PC runs ----------------

    def version(self) -> str:
        r = self.run(["dpkg-query", "-W", "-f=${Version}", PACKAGE])
        return r.stdout.strip() if r.returncode == 0 else ""

    def waiting(self) -> str:
        """A newer version this PC already knows of and hasn't installed, else ''."""
        m = re.search(r"^\s*Candidate:\s*(\S+)", self.run(["apt-cache", "policy", PACKAGE]).stdout, re.M)
        candidate = m.group(1) if m and _VERSION.fullmatch(m.group(1)) else ""
        return candidate if candidate and candidate != self.version() else ""

    def status(self) -> Dict:
        return {"version": self.version(), "channel": self.channel(),
                "source": os.path.exists(self.paths.source), "paused_until": self.paused_until(),
                "exam": os.path.exists(self.paths.exam), "unfinished": os.path.exists(self.paths.marker)}

    # ---------------- pause ----------------

    def paused_until(self) -> Optional[float]:
        text = _read(self.paths.paused).strip()
        if not re.fullmatch(r"[0-9]{1,12}", text):
            return None
        until = float(text)
        return until if until > self.clock() else None

    def pause(self, days: int = DEFAULT_PAUSE_DAYS) -> float:
        if isinstance(days, bool) or not isinstance(days, int) or not 1 <= days <= MAX_PAUSE_DAYS:
            raise UpdatesError(f"updates can be paused for 1 to {MAX_PAUSE_DAYS} days")
        until = int(self.clock()) + days * DAY
        _write(self.paths.paused, f"{until}\n")
        return float(until)

    def resume(self) -> bool:
        """End the pause. False when there was none."""
        was = self.paused_until() is not None
        with contextlib.suppress(FileNotFoundError):
            os.unlink(self.paths.paused)
        return was

    # ---------------- where updates come from ----------------

    def channel(self) -> str:
        m = re.search(r"^\s*channel\s*=\s*(\S+)\s*$", _read(self.paths.conf), re.M)
        return m.group(1) if m and m.group(1) in CHANNELS else "stable"

    def set_channel(self, name: str) -> bool:
        if name not in CHANNELS:
            raise UpdatesError("the channel is pilot or stable")
        _write(self.paths.conf, "# Which PRIMERS OS updates this PC gets: stable, or pilot (each update first).\n"
                                "# Change it with 'sudo primers-updates channel pilot|stable'.\n"
                                f"channel = {name}\n")
        return self.write_source()

    def write_source(self) -> bool:
        """The apt source for this PC's channel. Every update runs this, so an
        update can move the address or change the key. False, and no source,
        when this build carries no key: nothing unsigned is ever trusted."""
        url = _read(self.paths.url).strip()
        if not _read(self.paths.key).strip() or not re.fullmatch(r"https?://[^\s\[\]]+", url):
            with contextlib.suppress(FileNotFoundError):
                os.unlink(self.paths.source)
            return False
        _write(self.paths.source, "# PRIMERS OS updates. Written by primers-updates: change the channel with it.\n"
                                  f"deb [signed-by={self.paths.key}] {url} {self.channel()} main\n")
        return True


# ------------------------------------------------------------------ #
#  An update in progress, before an exam starts
# ------------------------------------------------------------------ #

def _stop_updater(run, pid_file: str, kill: Callable[[int, int], None]) -> None:
    """Ask unattended-upgrades to stop. It finishes the packages it is on and
    installs the rest another day. systemd wouldn't tell it: stopping
    apt-daily-upgrade.service only reaches the shell script around it."""
    run(["systemctl", "stop", "--no-block", "apt-daily.service"])
    pid = _read(pid_file).strip()
    if pid.isdigit() and int(pid) > 1:
        with contextlib.suppress(OSError):
            kill(int(pid), signal.SIGTERM)


@contextlib.contextmanager
def hold_packages(run: Callable[[Sequence[str]], subprocess.CompletedProcess] = _default_run,
                  lock: str = DPKG_LOCK, pid_file: str = UPDATER_PID, timeout: float = 120,
                  kill: Callable[[int, int], None] = os.kill) -> Iterator[None]:
    """Hold apt's lock so that nothing is installed inside the ``with`` block.
    A running background update is asked to stop first; raises
    :class:`Busy` if it is still going after ``timeout`` seconds."""
    try:
        fd = os.open(lock, os.O_RDWR | os.O_CLOEXEC)
    except FileNotFoundError:
        yield
        return
    try:
        deadline, asked = time.monotonic() + timeout, False
        while True:
            try:
                fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if not asked:
                    _stop_updater(run, pid_file, kill)
                    asked = True
                if time.monotonic() >= deadline:
                    raise Busy("an update is being installed")
                time.sleep(0.2)
        yield
    finally:
        os.close(fd)
