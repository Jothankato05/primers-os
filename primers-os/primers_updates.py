"""
primers-updates — updates of PRIMERS OS (installed as /usr/bin/primers-updates).

       primers-updates status                   the version, the channel, any pause
  sudo primers-updates pause [DAYS]             no background updates for DAYS days (7; 30 at most)
  sudo primers-updates resume                   end the pause
  sudo primers-updates channel [pilot|stable]   which updates this PC gets
  sudo primers-updates now                      look for updates and install them now

Updates install by themselves once a day, never during an exam and never on
mobile data. A pause always ends by itself.
"""

import argparse
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from core import updates  # noqa: E402

GATE = "/usr/lib/primers/updates-allowed"


def _when(t: float) -> str:
    return time.strftime("%A %d %B %Y, %H:%M", time.localtime(t))


def _parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="primers-updates", description="Updates of PRIMERS OS on this PC.")
    sub = p.add_subparsers(dest="command", required=True)
    sub.add_parser("status", help="the version, the channel, any pause")
    pa = sub.add_parser("pause", help="no background updates for some days, e.g. before an exam day")
    pa.add_argument("days", nargs="?", type=int, default=updates.DEFAULT_PAUSE_DAYS,
                    help=f"1 to {updates.MAX_PAUSE_DAYS} (default: {updates.DEFAULT_PAUSE_DAYS})")
    sub.add_parser("resume", help="end the pause")
    ch = sub.add_parser("channel", help="which updates this PC gets")
    ch.add_argument("name", nargs="?", choices=updates.CHANNELS)
    sub.add_parser("now", help="look for updates and install them now")
    sub.add_parser("write-source", help=argparse.SUPPRESS)      # run by every update
    return p


def cmd_status(up: updates.Updates) -> int:
    st = up.status()
    print(f"PRIMERS OS {st['version'] or '(version unknown: not installed as a package)'}")
    if not st["source"]:
        print("Updates: this build has no update source.")
    else:
        print(f"Updates: automatic ({st['channel']} channel)")
    if st["exam"]:
        print("An exam is running: nothing is installed until it ends.")
    if st["paused_until"]:
        print(f"Paused until {_when(st['paused_until'])}.")
    if st["unfinished"]:
        print("An update hasn't finished. It is completed at the next start.")
    waiting = up.waiting()
    if waiting:
        print(f"Waiting to be installed: {waiting}")
    return 0


def cmd_now() -> int:
    if subprocess.run([GATE]).returncode != 0:
        return 1
    r = subprocess.run(["apt-get", "update"])
    if r.returncode == 0:
        r = subprocess.run(["unattended-upgrade", "--verbose"])
    return 1 if r.returncode else cmd_status(updates.Updates())


def main(argv=None) -> int:
    args = _parser().parse_args(argv)
    up = updates.Updates()
    reads = args.command == "status" or (args.command == "channel" and not args.name)
    if not reads and os.geteuid() != 0:
        print("This changes the PC for everyone: use sudo.", file=sys.stderr)
        return 1
    try:
        if args.command == "status":
            return cmd_status(up)
        if args.command == "pause":
            print(f"Updates are paused until {_when(up.pause(args.days))}.")
        elif args.command == "resume":
            print("Updates are on again." if up.resume() else "Updates weren't paused.")
        elif args.command == "channel":
            if args.name:
                up.set_channel(args.name)
            print(up.channel())
        elif args.command == "now":
            return cmd_now()
        elif args.command == "write-source" and not up.write_source():
            print("primers-updates: this build has no update key, so no update source", file=sys.stderr)
        return 0
    except (updates.UpdatesError, OSError) as e:
        print(f"primers-updates: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
