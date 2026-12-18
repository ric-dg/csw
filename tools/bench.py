#!/usr/bin/env python3
"""Time csw's hot paths against the test fakes: no network, no real logins.

    python3 -I tools/bench.py [CSW] [--runs N] [--shell dash]

Builds a throwaway setup (4 accounts with fresh cached readings, a fake `claude`,
a fake `local-llm` whose probe takes 0.3 s, endpoints that take FAKE_LATENCY s),
then prints the median and min wall time of each scenario. Compare two versions:

    python3 -I tools/bench.py /tmp/csw.old ; python3 -I tools/bench.py
"""
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
FAKES = os.path.join(ROOT, "tests", "fakes")


def main() -> int:
    args = sys.argv[1:]
    runs, shell, csw = 15, shutil.which("dash") or "/bin/sh", os.path.join(ROOT, "csw")
    while args:
        a = args.pop(0)
        if a == "--runs":
            runs = int(args.pop(0))
        elif a == "--shell":
            shell = shutil.which(args.pop(0))
        else:
            csw = os.path.abspath(a)
    w = tempfile.mkdtemp(prefix="csw-bench.")
    try:
        return bench(w, csw, shell, runs)
    finally:
        shutil.rmtree(w, ignore_errors=True)


def bench(w: str, csw: str, shell: str, runs: int) -> int:
    b = os.path.join(w, "bin")
    os.makedirs(os.path.join(w, "shared", "projects"))
    os.makedirs(os.path.join(w, "fake"))
    os.makedirs(b)
    os.symlink(os.path.join(FAKES, "curl"), os.path.join(b, "curl"))
    os.symlink(os.path.join(FAKES, "claude"), os.path.join(b, "claude"))
    ll = os.path.join(w, "local-llm")
    with open(ll, "w") as f:  # a probe of a local Ollama that takes 0.3 s
        f.write('#!/bin/sh\nsleep 0.3\necho "coder @ http://127.0.0.1:11434"\n')
    os.chmod(ll, 0o755)
    env = {
        "PATH": b + ":/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
        "HOME": w, "FAKES": FAKES, "FAKE_STATE": os.path.join(w, "fake"),
        "XDG_DATA_HOME": os.path.join(w, "data"), "XDG_STATE_HOME": os.path.join(w, "state"),
        "XDG_CACHE_HOME": os.path.join(w, "cache"), "CSW_SHARED": os.path.join(w, "shared"),
        "CSW_TOKEN_URL": "http://fake/token", "CSW_USAGE_URL": "http://fake/usage", "TMPDIR": w,
        "FAKE_LATENCY": "0.2", "CSW_LOCAL": "0",
    }
    r = os.path.join(w, "data", "claude-accounts")

    def csw_run(*a: str, extra: dict = None, stdin: str = None) -> None:
        e = dict(env, **(extra or {}))
        subprocess.run([shell, csw, *a], env=e, input=stdin, text=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)

    exp = int((time.time() + 3600) * 1000)
    for n, tok in (("a", "SECRET-busy"), ("b", "SECRET-mid"), ("c", "SECRET-x"), ("d", "SECRET-y")):
        csw_run("add", n)
        with open(os.path.join(r, n, ".credentials.json"), "w") as f:
            json.dump({"claudeAiOauth": {"accessToken": tok, "refreshToken": "REFRESH-" + n, "expiresAt": exp}}, f)
        os.chmod(os.path.join(r, n, ".credentials.json"), 0o600)
    csw_run("use", "a")
    csw_run("ls", extra={"CSW_TTL": "0"})  # fresh readings for every account

    init = os.path.join(w, "init.sh")
    with open(init, "w") as f:
        subprocess.run([shell, csw, "init", "sh"], env=env, stdout=f, check=True)

    def auto(pct: str):
        return lambda: csw_run("auto", pct)

    def local_on():
        shutil.copy(ll, os.path.join(b, "local-llm"))

    scenarios = [
        ("version (startup cost)", [shell, csw, "version"], None, None),
        ("ls, readings cached", [shell, csw, "ls"], None, None),
        ("ls, readings cached, local-llm installed", [shell, csw, "ls"], {"CSW_LOCAL": "1"}, local_on),
        ("run, auto on, under threshold", [shell, csw, "run"], None, auto("95")),
        ("run, auto on, over threshold (switches)", [shell, csw, "run"], {"CSW_TTL": "0"}, auto("50")),
        ("init function, fast path", [shell, "-c", '. "$1"; claude', "_", init], None, auto("off")),
    ]
    print(f"csw: {csw}\nshell: {shell}  runs: {runs}  endpoint latency: {env['FAKE_LATENCY']} s\n")
    print(f"{'scenario':46} {'median':>9} {'min':>9}")
    for name, cmd, extra, setup in scenarios:
        if setup:
            setup()
        times = []
        for _ in range(runs):
            if "switches" in name:
                csw_run("use", "a")
            t = time.perf_counter()
            subprocess.run(cmd, env=dict(env, **(extra or {})), stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, check=False)
            times.append(time.perf_counter() - t)
        print(f"{name:46} {statistics.median(times) * 1000:8.1f}ms {min(times) * 1000:8.1f}ms")
    return 0


if __name__ == "__main__":
    sys.exit(main())
