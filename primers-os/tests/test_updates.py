"""Updates of PRIMERS OS itself: pausing, the channel, the source, waiting for a running update, Fleet."""

import fcntl
import os
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
OVERLAYS = os.path.join(os.path.dirname(ROOT), "primers-distro", "overlays")
sys.path.insert(0, ROOT)

from core import exam_mode as em, fleet, updates  # noqa: E402

DAY = 86400
NOW = 1_800_000_000.0


def done(argv, rc=0, out=""):
    return subprocess.CompletedProcess(list(argv), rc, out, "")


class Runner:
    def __init__(self, version="1.0.0~rc4", candidate="1.0.0~rc4"):
        self.version, self.candidate, self.calls = version, candidate, []

    def __call__(self, argv):
        self.calls.append(list(argv))
        if argv[0] == "dpkg-query":
            return done(argv, 0, self.version) if self.version else done(argv, 1)
        if argv[0] == "apt-cache":
            return done(argv, 0, f"primers-os:\n  Installed: {self.version}\n  Candidate: {self.candidate}\n")
        if argv[0] == "dpkg":
            return subprocess.run(list(argv), capture_output=True, text=True)
        return done(argv)


@pytest.fixture
def paths(tmp_path):
    p = updates.UpdatePaths(**{f: str(tmp_path / f) for f in updates.UpdatePaths.__dataclass_fields__})
    (tmp_path / "url").write_text("https://updates.example/primers\n")
    (tmp_path / "key").write_text("-----BEGIN PGP PUBLIC KEY BLOCK-----\n")
    return p


@pytest.fixture
def up(paths):
    return updates.Updates(paths, run=Runner(), clock=lambda: NOW)


# ---------------------------- pause ----------------------------

def test_pause_ends_by_itself(up, paths):
    assert up.paused_until() is None
    assert up.pause(7) == NOW + 7 * DAY
    assert up.paused_until() == NOW + 7 * DAY
    later = updates.Updates(paths, run=Runner(), clock=lambda: NOW + 7 * DAY + 1)
    assert later.paused_until() is None


@pytest.mark.parametrize("days", [0, -1, 31, 1000])
def test_pause_is_between_1_and_30_days(up, days):
    with pytest.raises(updates.UpdatesError, match="1 to 30"):
        up.pause(days)


def test_resume(up):
    up.pause(3)
    assert up.resume() is True
    assert up.paused_until() is None
    assert up.resume() is False


def test_a_damaged_pause_file_is_no_pause(up, paths):
    with open(paths.paused, "w") as f:
        f.write("soon\n")
    assert up.paused_until() is None


# ---------------------------- channel and source ----------------------------

def test_source_is_the_stable_channel_with_its_own_key(up, paths):
    assert up.channel() == "stable"
    assert up.write_source() is True
    with open(paths.source) as f:
        line = [x for x in f.read().splitlines() if x and not x.startswith("#")]
    assert line == [f"deb [signed-by={paths.key}] https://updates.example/primers stable main"]


def test_pilot_channel_survives_the_next_update(up, paths):
    up.set_channel("pilot")
    os.unlink(paths.source)
    assert up.write_source() is True                # what every update runs
    with open(paths.source) as f:
        assert f.read().rstrip().endswith("https://updates.example/primers pilot main")


def test_unknown_channel_is_refused(up):
    with pytest.raises(updates.UpdatesError, match="pilot or stable"):
        up.set_channel("nightly")


def test_a_damaged_channel_setting_means_stable(up, paths):
    with open(paths.conf, "w") as f:
        f.write("channel = ../../etc\n")
    assert up.channel() == "stable"


@pytest.mark.parametrize("missing", ["key", "url"])
def test_no_source_without_a_key_or_address(up, paths, missing):
    up.write_source()
    os.unlink(getattr(paths, missing))
    assert up.write_source() is False
    assert not os.path.exists(paths.source)
    assert up.status()["source"] is False


# ---------------------------- status ----------------------------

def test_status(up, paths):
    up.write_source()
    st = up.status()
    assert st == {"version": "1.0.0~rc4", "channel": "stable", "source": True, "paused_until": None,
                  "exam": False, "unfinished": False}
    up.pause(1)
    open(paths.exam, "w").close()
    open(paths.marker, "w").close()
    st = up.status()
    assert (st["paused_until"], st["exam"], st["unfinished"]) == (NOW + DAY, True, True)


def test_version_without_the_package(paths):
    assert updates.Updates(paths, run=Runner(version=""), clock=lambda: NOW).version() == ""


def test_waiting_version(paths):
    run = Runner(version="1.0.0~rc4", candidate="1.0.0~rc5")
    assert updates.Updates(paths, run=run, clock=lambda: NOW).waiting() == "1.0.0~rc5"
    assert updates.Updates(paths, run=Runner(), clock=lambda: NOW).waiting() == ""
    assert updates.Updates(paths, run=Runner(candidate="(none)"), clock=lambda: NOW).waiting() == ""


def test_newest():
    assert updates.newest(["1.0.0~rc9", "1.0.0~rc10", "1.0.0~rc4"]) == "1.0.0~rc10"
    assert updates.newest(["1.0.0~rc4", "1.0.0", "", "not a version!"]) == "1.0.0"
    assert updates.newest([]) == ""


# ---------------------------- a running update ----------------------------

def test_nothing_running(tmp_path):
    lock = tmp_path / "lock"
    lock.touch()
    run = Runner()
    with updates.hold_packages(run=run, lock=str(lock), pid_file=str(tmp_path / "none")):
        assert _locked_elsewhere(lock)              # nothing else can install meanwhile
    assert not _locked_elsewhere(lock)


def _locked_elsewhere(path) -> bool:
    code = ("import fcntl,sys\nf=open(sys.argv[1],'r+')\n"
            "try:\n fcntl.lockf(f, fcntl.LOCK_EX|fcntl.LOCK_NB)\nexcept OSError:\n sys.exit(7)\n")
    return subprocess.run([sys.executable, "-c", code, str(path)]).returncode == 7


def _holder(path, seconds):
    code = ("import fcntl,sys,time\nf=open(sys.argv[1],'r+')\nfcntl.lockf(f, fcntl.LOCK_EX)\n"
            "print('held', flush=True)\ntime.sleep(float(sys.argv[2]))\n")
    p = subprocess.Popen([sys.executable, "-c", code, str(path), str(seconds)], stdout=subprocess.PIPE, text=True)
    assert p.stdout.readline() == "held\n"
    return p


def test_waits_for_a_running_update(tmp_path):
    lock = tmp_path / "lock"
    lock.touch()
    p = _holder(lock, 0.6)
    try:
        with updates.hold_packages(run=Runner(), lock=str(lock), pid_file=str(tmp_path / "none"), timeout=20):
            pass
    finally:
        p.kill()
        p.wait()


def test_asks_the_updater_to_stop_and_gives_up_after_the_timeout(tmp_path):
    lock = tmp_path / "lock"
    lock.touch()
    pid_file = tmp_path / "pid"
    pid_file.write_text("4242\n")
    p, run, killed = _holder(lock, 60), Runner(), []
    try:
        with pytest.raises(updates.Busy):
            with updates.hold_packages(run=run, lock=str(lock), pid_file=str(pid_file), timeout=0.3,
                                       kill=lambda pid, sig: killed.append(pid)):
                pytest.fail("must not get here while an update holds the lock")
    finally:
        p.kill()
        p.wait()
    assert killed == [4242]                         # once: it finishes the step it is on


def test_no_dpkg_no_waiting(tmp_path):
    with updates.hold_packages(run=Runner(), lock=str(tmp_path / "missing"), pid_file=str(tmp_path / "none")):
        pass


# ---------------------------- the gate the timers and apt use ----------------------------

@pytest.fixture
def gate(tmp_path):
    exam, paused = tmp_path / "exam.conf", tmp_path / "paused"
    script = os.path.join(OVERLAYS, "usr/lib/primers/updates-allowed")

    def call(*args):
        return subprocess.run(["sh", script, *args], capture_output=True, text=True,
                              env={**os.environ, "PRIMERS_EXAM_CONF": str(exam), "PRIMERS_PAUSED": str(paused)})
    call.exam, call.paused = exam, paused
    return call


def test_gate_open(gate):
    assert gate().returncode == 0 and gate("--apt").returncode == 0


def test_gate_closed_during_an_exam(gate):
    gate.exam.touch()
    assert gate().returncode == 1 and "exam" in gate().stdout
    r = gate("--apt")
    assert r.returncode == 1 and "primers-exam stop" in r.stderr


def test_gate_closed_while_paused_but_an_administrator_may_install(gate):
    import time
    gate.paused.write_text(f"{int(time.time()) + 3600}\n")
    assert gate().returncode == 1 and "paused" in gate().stdout
    assert gate("--apt").returncode == 0
    gate.paused.write_text(f"{int(time.time()) - 1}\n")
    assert gate().returncode == 0
    gate.paused.write_text("rubbish; exit 1\n")
    assert gate().returncode == 0


def test_every_background_download_asks_the_gate():
    for unit in ("apt-daily", "apt-daily-upgrade", "fwupd-refresh"):
        with open(os.path.join(OVERLAYS, f"etc/systemd/system/{unit}.service.d/50-primers-data-saver.conf")) as f:
            lines = f.read().splitlines()
        assert "ExecCondition=/usr/lib/primers/updates-allowed" in lines
        assert "ExecCondition=/usr/lib/primers/unmetered-network" in lines


# ---------------------------- Exam Mode ----------------------------

def test_exam_refuses_to_start_on_a_pc_being_updated(monkeypatch):
    from contextlib import contextmanager

    @contextmanager
    def busy(**_):
        raise updates.Busy("busy")
        yield
    monkeypatch.setattr(em.updates, "hold_packages", busy)
    exam = em.ExamMode.__new__(em.ExamMode)
    exam.run, exam.paths = Runner(), em.ExamPaths()
    with pytest.raises(em.ExamError, match="installing an update.*few minutes"):
        with exam._no_update_running():
            pytest.fail("the exam started")


# ---------------------------- Fleet ----------------------------

def _agent(tmp_path, run):
    a = fleet.Agent.__new__(fleet.Agent)
    a.paths = fleet.FleetPaths(root=str(tmp_path / "fleet"), log=str(tmp_path / "fleet.jsonl"))
    a.run = run
    return a


def test_fleet_pauses_and_resumes(tmp_path):
    calls = []

    def run(argv, timeout=None):
        calls.append(argv)
        return done(argv, 0, "ok")
    a = _agent(tmp_path, run)
    assert a.handle({"cmd": "updates-pause", "args": {"days": 3}}, "inv", "10.0.0.1")["ok"]
    assert a.handle({"cmd": "updates-resume", "args": {}}, "inv", "10.0.0.1")["ok"]
    assert calls == [["primers-updates", "pause", "3"], ["primers-updates", "resume"]]


@pytest.mark.parametrize("days", ["3; reboot", None, 0, 31, True, 2.5])
def test_fleet_refuses_a_bad_pause(tmp_path, days):
    a = _agent(tmp_path, lambda *_a, **_k: pytest.fail("ran"))
    assert a.handle({"cmd": "updates-pause", "args": {"days": days}}, "inv", "10.0.0.1")["ok"] is False


def test_fleet_status_marks_pcs_that_are_behind():
    pcs = [fleet.PC(name=f"lab-0{i}", address=f"10.0.0.{i}", port=1, cert="") for i in (1, 2, 3)]
    rows = {"lab-01": {"ok": True, "status": {"version": "1.0.0~rc5"}},
            "lab-02": {"ok": True, "status": {"version": "1.0.0~rc4", "updates_paused": True}},
            "lab-03": {"ok": True, "status": {}}}       # a PC from before updates existed
    lines = fleet.format_status(rows, pcs).splitlines()
    assert "VERSION" in lines[0]
    assert "1.0.0~rc5" in lines[1] and "behind" not in lines[1]
    assert "1.0.0~rc4 (behind, paused)" in lines[2]
    assert "?" in lines[3] and "behind" not in lines[3]
