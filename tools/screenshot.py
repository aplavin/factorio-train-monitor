#!/usr/bin/env python3
"""
Take a full screenshot of the train-station-history window for the mod portal.

Run it after changing the mod; it writes ../screenshot.png (in the mod root).

Graphical `--host`+RCON can't host a save non-interactively and headless `--start-server` never
renders a GUI, so neither can screenshot the window. This loads a real save graphically with
`--load-game` and a tiny companion mod (tools/tsh-shot) opens the window, waits ~15s for the on-load
achievement popups to fade, and takes one full screenshot.

Requires a real display/GPU (run on the desktop, not headless CI).

Usage: python3 tools/screenshot.py [SAVE]      # SAVE defaults to r24.zip
"""
import argparse, json, os, shutil, subprocess, sys, time

TOOLS = os.path.dirname(os.path.abspath(__file__))
MOD_ROOT = os.path.dirname(TOOLS)                 # .../mods/train-station-history
REAL_MODS = os.path.dirname(MOD_ROOT)             # .../mods
USER_DIR = os.path.dirname(REAL_MODS)             # .../factorio
SAVES_DIR = os.path.join(USER_DIR, "saves")
FACTORIO = "/Applications/factorio.app/Contents/MacOS/factorio"
FACTORIO_DATA = "/Applications/factorio.app/Contents/data"
HARNESS_SRC = os.path.join(TOOLS, "tsh-shot")
HARNESS = "tsh-shot"
OUT_PNG = os.path.join(MOD_ROOT, "screenshot.png")
# Persistent build dir (NOT under $TMPDIR).
BUILD = os.path.join(os.path.expanduser("~"), ".cache", "tsh-shot-build")


def build_env():
    """Isolated mod-directory: symlink every mod the save needs, plus the tsh-shot harness, with a
    mod-list.json enabling it. An isolated --config keeps its write-data/lock separate, so this
    coexists with a running game; nothing in the real mods dir is modified."""
    mods = os.path.join(BUILD, "mods")
    write = os.path.join(BUILD, "write")
    if os.path.isdir(mods):
        shutil.rmtree(mods)          # all entries are symlinks + a regenerated mod-list.json
    os.makedirs(mods, exist_ok=True)
    os.makedirs(write, exist_ok=True)

    for entry in os.listdir(REAL_MODS):
        if entry != "mod-list.json":
            os.symlink(os.path.join(REAL_MODS, entry), os.path.join(mods, entry))
    os.symlink(HARNESS_SRC, os.path.join(mods, HARNESS))

    with open(os.path.join(REAL_MODS, "mod-list.json")) as f:
        ml = json.load(f)
    if not any(m["name"] == HARNESS for m in ml["mods"]):
        ml["mods"].append({"name": HARNESS, "enabled": True})
    for m in ml["mods"]:
        if m["name"] == HARNESS:
            m["enabled"] = True
    with open(os.path.join(mods, "mod-list.json"), "w") as f:
        json.dump(ml, f, indent=2)

    config = os.path.join(BUILD, "config.ini")
    with open(config, "w") as f:
        f.write(f"[path]\nread-data={FACTORIO_DATA}\nwrite-data={write}\n")
    return mods, config, os.path.join(write, "script-output")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("save", nargs="?", default="r24.zip")
    ap.add_argument("--timeout", type=float, default=180.0)
    args = ap.parse_args()

    save = args.save if os.path.isabs(args.save) else os.path.join(SAVES_DIR, args.save)
    if not os.path.exists(save):
        print("save not found:", save); sys.exit(2)

    mods, config, script_output = build_env()
    os.makedirs(script_output, exist_ok=True)
    marker = os.path.join(script_output, "tsh-done")
    png = os.path.join(script_output, "tsh.png")
    for f in (marker, png):
        if os.path.exists(f):
            os.remove(f)

    cmd = [FACTORIO, "--load-game", save, "--config", config, "--mod-directory", mods,
           "--disable-audio", "--disable-migration-window", "--window-size", "1920x1080"]
    log_path = os.path.join(BUILD, "factorio.log")
    log = open(log_path, "w")
    print("launching factorio (graphical)...")
    proc = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic() + args.timeout
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                print("factorio exited early, rc =", proc.returncode, "- see", log_path); sys.exit(3)
            if os.path.exists(marker):
                break
            time.sleep(1)
        else:
            print("timed out waiting for harness - see", log_path); sys.exit(3)
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
        log.close()

    if not os.path.exists(png):
        print("screenshot missing - see", log_path); sys.exit(4)
    shutil.copyfile(png, OUT_PNG)
    print("wrote", OUT_PNG)


if __name__ == "__main__":
    main()
