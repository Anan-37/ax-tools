#!/usr/bin/env python3
"""Black-box tests for ax's window memory (--window latest / --window prev).

Run: python3 tests/window-prev-test.py
Needs Accessibility permission and at least one running app with a window.
Uses AX_STATE_DIR so the real temp state files are never touched.
"""
import json
import os
import pathlib
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
AX = str(ROOT / "ax")
STATE = tempfile.mkdtemp(prefix="ax-window-test-")
ENV = {**os.environ, "AX_STATE_DIR": STATE}


def run(*args):
    return subprocess.run([AX, *args], env=ENV, capture_output=True, text=True)


def out_json(*args):
    r = run(*args)
    if r.returncode != 0:
        raise AssertionError(f"ax {' '.join(args)} failed: {r.stderr.strip()}")
    return json.loads(r.stdout)


def pick_live_window():
    apps = out_json("apps", "--json")["apps"]
    for a in apps:
        w = out_json("windows", a["name"], "--json")["windows"]
        if not w:
            continue
        # ax windows comes from CGWindow; a --window read also needs a real AXWindow.
        probe = run(a["name"], "--limit", "4")
        if "AXWindow ::" not in probe.stdout:
            continue
        for win in w:
            if win.get("layer") == 0 and win.get("w", 0) >= 40 and win.get("h", 0) >= 40:
                return a["name"], a["pid"], win["id"]
    raise SystemExit("skip: no readable live AX window found")


def state_path(kind, pid):
    return os.path.join(STATE, f"ax-{kind}-window-{pid}.txt")


def write_state(kind, pid, value):
    with open(state_path(kind, pid), "w") as f:
        f.write(str(value))


def expect_fail(args, *needles):
    r = run(*args)
    assert r.returncode != 0, f"expected failure for {args}, got success: {r.stdout[:200]}"
    s = r.stderr + r.stdout
    for n in needles:
        assert n in s, f"missing {n!r} in output for {args}: {s.strip()[:300]}"


def main():
    app, pid, win = pick_live_window()
    print(f"using live window {win} from {app} pid {pid}")

    # 1. no prev marker yet -> explicit message, not a parse error
    expect_fail([app, "--window", "prev"], "还没有", "prev")

    # 2. prev pointing at a live window works
    write_state("prev", pid, win)
    r = run(app, "--window", "prev", "--limit", "5")
    assert r.returncode == 0, f"live --window prev failed: {r.stderr.strip()}"
    assert r.stdout.strip(), "--window prev produced no output"

    # 3. prev pointing at a closed/nonexistent window is rejected clearly
    write_state("prev", pid, 4294967294)
    expect_fail([app, "--window", "prev"], "不在", "prev")

    # 4. latest pointing at a closed/nonexistent window is rejected too
    write_state("latest", pid, 4294967294)
    expect_fail([app, "--window", "latest"], "不在", "latest")

    # 5. latest pointing at a live window still works
    write_state("latest", pid, win)
    r = run(app, "--window", "latest", "--limit", "5")
    assert r.returncode == 0, f"live --window latest failed: {r.stderr.strip()}"

    # 6. a marker for another app's window is rejected (same-app only)
    other = next(a for a in out_json("apps", "--json")["apps"] if a["pid"] != pid)
    write_state("prev", other["pid"], win)
    expect_fail([str(other["pid"]), "--window", "prev"], "不属于")

    print("PASS window-prev-test")


if __name__ == "__main__":
    main()
