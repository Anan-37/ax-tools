#!/usr/bin/env python3
"""End-to-end test: ax click --follow stores latest, then the next follow
turns the still-alive old latest into prev, and --window prev reads it.

Uses a tiny compiled Cocoa app (window-follow-testapp) whose button opens
a new window, with AX_STATE_DIR pointed at a throwaway directory.
"""
import json
import os
import pathlib
import subprocess
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
AX = str(ROOT / "ax")
APP = str(ROOT / "tests" / "window-follow-testapp")
STATE = tempfile.mkdtemp(prefix="ax-follow-test-")
ENV = {**os.environ, "AX_STATE_DIR": STATE}

if not os.path.exists(APP):
    subprocess.run(["swiftc", "-O", str(ROOT / "tests" / "window-follow-testapp.swift"), "-o", APP, "-framework", "AppKit"], check=True)


def run(*args):
    return subprocess.run([AX, *args], env=ENV, capture_output=True, text=True, timeout=30)


def expect_json(args):
    r = run(*args)
    if r.returncode != 0:
        raise AssertionError(f"ax {' '.join(args)} failed: {r.stderr.strip()}")
    return json.loads(r.stdout)


def button_ref(app_pid, *window_args):
    d = expect_json([str(app_pid), *window_args, "--limit", "100", "--refs"])
    for e in d["refs"]:
        if e["role"] == "AXButton" and e["name"] == "Open Next Window":
            return e["ref"]
    raise AssertionError("Open Next Window button not found in tree")


def wait_for(fn, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        try:
            v = fn()
            if v:
                return v
        except Exception:
            pass
        time.sleep(0.25)
    raise AssertionError("timeout waiting for condition")


def main():
    proc = subprocess.Popen([APP], env=ENV)
    try:
        def ready():
            d = expect_json(["windows", str(proc.pid), "--json"])
            return d["windows"]
        wins = wait_for(ready)
        assert len(wins) == 1, wins
        wid0 = wins[0]["id"]

        ref = button_ref(proc.pid)
        r = run("click", str(proc.pid), str(ref), "--follow-wait", "2000")
        assert r.returncode == 0, (r.stdout, r.stderr)
        latest1 = int(open(os.path.join(STATE, f"ax-latest-window-{proc.pid}.txt")).read())
        assert latest1 != wid0, f"follow did not record the new window: {r.stdout} {r.stderr}"
        prev_path = os.path.join(STATE, f"ax-prev-window-{proc.pid}.txt")
        assert not os.path.exists(prev_path), "prev must not exist after the first follow"

        t = run(str(proc.pid), "--window", "latest", "--limit", "100").stdout
        assert "Window 1" in t, t[:300]
        ref2 = button_ref(proc.pid, "--window", "latest")
        r2 = run("click", str(proc.pid), str(ref2), "--window", "latest", "--follow-wait", "2000")
        assert r2.returncode == 0, (r2.stdout, r2.stderr)
        latest2 = int(open(os.path.join(STATE, f"ax-latest-window-{proc.pid}.txt")).read())
        assert latest2 != latest1, f"latest did not move: {r2.stdout} {r2.stderr}"
        prev2 = int(open(prev_path).read())
        assert prev2 == latest1, f"prev={prev2} should equal old latest {latest1}"

        t = run(str(proc.pid), "--window", "prev", "--limit", "100").stdout
        assert "Window 1" in t, f"--window prev did not read window 1: {t[:300]}"
        print("PASS window-follow-test latest=%d prev=%d latest2=%d" % (latest1, prev2, latest2))
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()


if __name__ == "__main__":
    main()
