#!/usr/bin/env python3
"""Regenerate nav meshes on the offline navgen srcds (ports 27115/27105, no players, no bots).

  navgen.py start                 start the headless server (systemd unit tf2-navgen)
  navgen.py stop
  navgen.py gen <map> [<map>...]  back up and regenerate each map's tf/maps/<map>.nav
  navgen.py cmd <console line>    send one console command and print its output

Each map: load, drop every plugin but atlas_navgen, open doors/gates and seed every spawn,
objective, cart node and pickup (navgen_prepare), then nav_generate (which analyzes and saves)."""
import os, shutil, subprocess, sys, time

NAVGEN = "/srv/tf2/navgen"
FIFO = f"{NAVGEN}/console.in"
LOG = f"{NAVGEN}/srcds.log"
MAPS = "/srv/tf2/server/tf/maps"
BACKUP = "/srv/tf2/backups/navs-" + time.strftime("%Y%m%d")
UNIT = "tf2-navgen"


def running():
    return subprocess.run(["systemctl", "is-active", "--quiet", UNIT]).returncode == 0


def send(line):
    with open(FIFO, "w") as f:
        f.write(line + "\n")


def log_size():
    return os.path.getsize(LOG) if os.path.exists(LOG) else 0


def wait_for(marker, since, timeout, fail=()):
    """Wait until marker shows up in the log after byte offset `since`; returns the text read."""
    end = time.time() + timeout
    while time.time() < end:
        if not running():
            return None
        with open(LOG, "rb") as f:
            f.seek(since)
            text = f.read().decode("utf-8", "replace")
        if marker in text:
            return text
        for bad in fail:
            if bad in text:
                return None
        time.sleep(2)
    return None


def start(first="cp_badlands"):
    if running():
        return True
    open(LOG, "w").close()
    subprocess.run(["sudo", "systemctl", "reset-failed", UNIT], stderr=subprocess.DEVNULL)
    subprocess.run(["sudo", "systemd-run", f"--unit={UNIT}", "--uid=tf2server", "--gid=tf2server",
                    "-p", "Nice=10", "-p", "MemoryMax=3G", "-p", "CPUWeight=50",
                    "-p", f"StandardOutput=append:{LOG}", "-p", f"StandardError=append:{LOG}",
                    f"{NAVGEN}/navgen-srcds.sh", first], check=True)
    time.sleep(3)
    send("echo NAVGEN_BOOT")
    return wait_for("NAVGEN_BOOT", 0, 300) is not None


def stop():
    subprocess.run(["sudo", "systemctl", "stop", UNIT])


def load(m):
    mark = log_size()
    send(f"map {m}")
    send(f"echo NAVGEN_LOADED_{m}")
    if wait_for(f"NAVGEN_LOADED_{m}", mark, 240) is None:
        return False
    send("sv_cheats 1")
    send("sm plugins unload_all")
    send("sm plugins load disabled/atlas_navgen")
    send("tf_bot_quota 0")
    send("tf_bot_kick all")
    mark = log_size()
    send(f"echo NAVGEN_PLUGINS_{m}")
    return wait_for(f"NAVGEN_PLUGINS_{m}", mark, 60) is not None


def gen(m, safe=False):
    t0 = time.time()
    path = f"{MAPS}/{m}.nav"
    os.makedirs(BACKUP, exist_ok=True)
    if os.path.exists(path) and not os.path.exists(f"{BACKUP}/{m}.nav"):
        shutil.copy2(path, f"{BACKUP}/{m}.nav")
    if not load(m):
        return f"{m} load-failed"
    mark = log_size()
    send("navgen_prepare noopen" if safe else "navgen_prepare")
    text = wait_for("navgen_prepare:", mark, 60)
    seeds = text.split("navgen_prepare:")[1].split()[0] if text else "?"
    time.sleep(4)   # doors take a moment to swing open
    mark = log_size()
    send("nav_generate")
    text = wait_for("saved", mark, 3600, fail=("Segmentation fault", "Aborted"))
    reseed = text.split("seeded from")[1].split()[0] if text and "seeded from" in text else "?"
    seeds = f"{seeds}/{reseed}"
    if text is None:
        return f"{m} generate-failed seeds={seeds} {int(time.time() - t0)}s"
    return f"{m} ok seeds={seeds} {int(time.time() - t0)}s"


def main():
    if len(sys.argv) < 2:
        print(__doc__); return
    cmd = sys.argv[1]
    if cmd == "start":
        print("started" if start() else "failed to start")
    elif cmd == "stop":
        stop()
    elif cmd == "cmd":
        mark = log_size()
        send(" ".join(sys.argv[2:]))
        time.sleep(2)
        with open(LOG, "rb") as f:
            f.seek(mark); print(f.read().decode("utf-8", "replace"))
    elif cmd == "gen":
        force = "--force" in sys.argv
        safe = "--safe" in sys.argv
        done = set()
        today = time.strftime("%F")
        if os.path.exists(f"{NAVGEN}/regen.txt") and not force:
            for l in open(f"{NAVGEN}/regen.txt"):
                p = l.split()
                if len(p) >= 4 and p[0] == today and p[3] == "ok": done.add(p[2])
        for m in [a for a in sys.argv[2:] if not a.startswith("--")]:
            if m in done:
                continue
            if not running() and not start(m):
                print(f"{m} server-failed", flush=True); continue
            res = gen(m, safe)
            print(res, flush=True)
            with open(f"{NAVGEN}/regen.txt", "a") as f:
                f.write(time.strftime("%F %T ") + res + "\n")


if __name__ == "__main__":
    main()
