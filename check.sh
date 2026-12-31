#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
export LINK_RUN="$RUNNER_TEMP/go-source-index-gate"
mkdir -p "$LINK_RUN/bin"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
pin=4e64408a96aef402a745757969c010764b5fad43
git fetch -q origin +refs/pull/3372/head:refs/remotes/pr/3372
test "$(git rev-parse refs/remotes/pr/3372)" = "$pin"
for side in base trial; do git worktree add -q --detach "$LINK_RUN/$side" "$base"; done
git -C "$LINK_RUN/trial" -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$pin"
test "$(git -C "$LINK_RUN/trial" rev-parse HEAD^{tree})" = f30fa6f1e01c06eddd344c15cdfc1d5d75319276
for side in base trial; do
  (cd "$LINK_RUN/$side" && go build -trimpath -buildvcs=false -o "$LINK_RUN/bin/$side" ./cmd/gortex/)
done
fixture() {
  local project=$1 repo=$2 pin=$3
  local dest="$LINK_RUN/$project"
  mkdir -p "$dest"
  curl -fsSL --retry 2 "https://codeload.github.com/$repo/tar.gz/$pin" -o "$dest/source.tgz"
  gzip -dc "$dest/source.tgz" > "$dest/source.tar"
  test "$(git get-tar-commit-id < "$dest/source.tar")" = "$pin"
  tar -xf "$dest/source.tar" -C "$dest" --strip-components=1 --exclude='source.tar' --exclude='source.tgz'
  rm "$dest/source.tgz" "$dest/source.tar"
}
printf '%s' 'import os, shutil, subprocess, sys, threading, time, urllib.request

def say(*args):
    print(*args, flush=True)

def cpu(pid):
    """CPU seconds of a process and whether it has running children."""
    if os.path.isdir('"'"'/proc/self'"'"'):
        ticks, kids = 0, False
        for d in os.listdir('"'"'/proc'"'"'):
            if d.isdigit():
                try:
                    s = open(f'"'"'/proc/{d}/stat'"'"').read().rsplit('"'"')'"'"', 1)[1].split()
                except OSError:
                    continue
                if int(d) == pid:
                    ticks = int(s[11]) + int(s[12])
                elif int(s[1]) == pid and s[0] != '"'"'Z'"'"':
                    kids = True
        return ticks / os.sysconf('"'"'SC_CLK_TCK'"'"'), kids
    t = subprocess.run(['"'"'ps'"'"', '"'"'-o'"'"', '"'"'time='"'"', '"'"'-p'"'"', str(pid)], capture_output=True, text=True).stdout.strip().split('"'"':'"'"')
    kids = subprocess.run(['"'"'pgrep'"'"', '"'"'-P'"'"', str(pid)], capture_output=True).returncode == 0
    return (sum(float(x) * 60 ** n for n, x in enumerate(reversed(t))) if t != ['"'"''"'"'] else 0), kids


class Daemon:
    def __init__(self, root, binary, port, trees):
        self.root, self.binary, self.port, self.store, self.repo = root, binary, port, root / '"'"'store.sqlite'"'"', root / os.environ.get('"'"'FOLDER'"'"', '"'"'repo'"'"')
        for d in ('"'"'home'"'"', '"'"'tmp'"'"', self.repo.name):
            (root / d).mkdir(parents=True)
        config_root, drop = str(root / '"'"'home'"'"'), ('"'"'GORTEX_'"'"', '"'"'GIT_'"'"', '"'"'XDG_'"'"', '"'"'GITHUB_'"'"', '"'"'RUNNER_'"'"', '"'"'ACTIONS_'"'"')
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(drop)}
        for name in ('"'"'GOCACHE'"'"', '"'"'GOMODCACHE'"'"', '"'"'GOPATH'"'"'):
            self.env[name] = subprocess.run(['"'"'go'"'"', '"'"'env'"'"', name], capture_output=True, text=True, check=True).stdout.strip()
        self.env.update({k: config_root for k in ('"'"'XDG_CONFIG_HOME'"'"', '"'"'XDG_CACHE_HOME'"'"', '"'"'XDG_DATA_HOME'"'"', '"'"'XDG_RUNTIME_DIR'"'"')})
        self.env.update(TMPDIR=str(root / '"'"'tmp'"'"'), GORTEX_DAEMON_SOCKET=str(root / '"'"'d.sock'"'"'), GORTEX_DAEMON_PIDFILE=str(root / '"'"'d.pid'"'"'),
                        GORTEX_DAEMON_LOGFILE=str(root / '"'"'daemon.log'"'"'), GORTEX_POTION_DOWNLOAD='"'"'0'"'"', GORTEX_GO_TYPES='"'"'1'"'"', GORTEX_DAEMON_HTTP_TOKEN='"'"'trial-only'"'"')
        self.git('"'"'init'"'"', '"'"'-q'"'"', '"'"'-b'"'"', '"'"'start'"'"', '"'"'.'"'"')
        for branch, tree in reversed(trees):  # the first one stays checked out
            for x in self.repo.iterdir():
                if x.name != '"'"'.git'"'"':
                    shutil.rmtree(x) if x.is_dir() else x.unlink()
            shutil.copytree(tree, self.repo, dirs_exist_ok=True)
            self.git('"'"'checkout'"'"', '"'"'-q'"'"', '"'"'-B'"'"', branch)
            self.git('"'"'add'"'"', '"'"'-A'"'"', '"'"'-f'"'"', '"'"'.'"'"')
            self.git('"'"'commit'"'"', '"'"'-qm'"'"', branch)
        self.log = open(root / '"'"'stdout.txt'"'"', '"'"'w'"'"')
        self.p = subprocess.Popen([binary, '"'"'daemon'"'"', '"'"'start'"'"', '"'"'--backend-path'"'"', str(self.store), '"'"'--http-addr'"'"', f'"'"'127.0.0.1:{port}'"'"'],
                                  cwd=root, env=self.env, stdin=subprocess.DEVNULL, stdout=self.log, stderr=subprocess.STDOUT)
        self.wait(lambda: urllib.request.urlopen(urllib.request.Request(f'"'"'http://127.0.0.1:{port}/v1/health'"'"', headers={'"'"'Authorization'"'"': '"'"'Bearer trial-only'"'"'}), timeout=5).status == 200, '"'"'the daemon did not answer'"'"')
        self.prepare_cache()
        self.track_wall_start = time.time()
        self.track_start = time.monotonic()
        self.peak_kib = 0
        self.sample_stop = threading.Event()
        sampler = threading.Thread(target=self.sample_rss, daemon=True)
        sampler.start()
        self.wait(lambda: subprocess.run([binary, '"'"'track'"'"', '"'"'--loading-wait'"'"', '"'"'30m'"'"', str(self.repo)], cwd=self.repo, env=self.env,
                                         stdout=subprocess.DEVNULL, stderr=self.log).returncode == 0, '"'"'the repository could not be tracked'"'"')
        self.track_seconds = time.monotonic() - self.track_start
        self.settle(15)
        self.sample_stop.set()
        sampler.join(2)

    def prepare_cache(self):
        if os.environ["CACHE_STATE"] == "warm":
            for folder, dirs, names in os.walk(self.repo):
                dirs[:] = [name for name in dirs if name != ".git"]
                for name in names:
                    if name.endswith((".go", ".mod", ".sum", ".work")):
                        with open(os.path.join(folder, name), "rb") as source:
                            source.read()
            return
        assert os.environ.get("GITHUB_ACTIONS") == "true"
        assert os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
        subprocess.run(["sync"], check=True)
        if sys.platform == "linux":
            subprocess.run(["sudo", "-n", "sh", "-c", "echo 3 > /proc/sys/vm/drop_caches"], check=True)
        elif sys.platform == "darwin":
            subprocess.run(["sudo", "-n", "/usr/sbin/purge"], check=True)
        else:
            raise RuntimeError(f"unknown page-cache control for {sys.platform}")

    def sample_rss(self):
        while not self.sample_stop.is_set() and self.p.poll() is None:
            try:
                if sys.platform == "linux":
                    status = open(f"/proc/{self.p.pid}/status").read().splitlines()
                    value = next(int(line.split()[1]) for line in status if line.startswith("VmHWM:"))
                else:
                    value = int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(self.p.pid)], text=True).strip())
                self.peak_kib = max(self.peak_kib, value)
            except (OSError, ValueError, StopIteration, subprocess.CalledProcessError):
                pass
            self.sample_stop.wait(.2)

    def fail(self, why):
        self.log.flush()
        say(why, '"'"'\n'"'"'.join((self.root / '"'"'stdout.txt'"'"').read_text(errors='"'"'replace'"'"').split('"'"'\n'"'"')[-25:]))
        self.p.poll() is None and self.p.kill()
        sys.exit(1)

    def wait(self, ready, failed, limit=600):
        start = time.time()
        while time.time() - start < limit and self.p.poll() is None:
            try:
                if ready():
                    return
            except OSError:
                pass
            time.sleep(1)
        self.fail(failed)

    def git(self, *a):
        own = ['"'"'-c'"'"', '"'"'user.name=t'"'"', '"'"'-c'"'"', '"'"'user.email=t@example.invalid'"'"', '"'"'-c'"'"', '"'"'core.autocrlf=false'"'"', '"'"'-c'"'"', '"'"'gc.auto=0'"'"', '"'"'-c'"'"', '"'"'maintenance.auto=false'"'"']
        subprocess.run(['"'"'git'"'"', *own, *a], cwd=self.repo, env=self.env, check=True, stdout=subprocess.DEVNULL)

    def settle(self, seconds, limit=1800):
        """Waits until the daemon has no child process and uses less than a fifth of one CPU for that long."""
        time.sleep(4)
        start = began = time.time()
        used, _ = cpu(self.p.pid)
        while time.time() - began < seconds:
            time.sleep(1)
            now, kids = cpu(self.p.pid)
            if now - used > .2 or kids:
                began = time.time()
            used = now
            if self.p.poll() is not None or time.time() - start > limit:
                self.fail('"'"'the daemon stopped or never went idle'"'"')

    def put(self, tree, name):
        """Writes one file of a tree in one step, or removes it."""
        source, target = tree / name, self.repo / name
        if source.exists():
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, self.root / '"'"'tmp'"'"' / '"'"'next'"'"')
            os.replace(self.root / '"'"'tmp'"'"' / '"'"'next'"'"', target)
        elif target.exists():
            target.unlink()

    def stop(self):
        if self.p.poll() is None:
            subprocess.run([self.binary, '"'"'daemon'"'"', '"'"'stop'"'"'], cwd=self.repo, env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                self.p.wait(300)
            except subprocess.TimeoutExpired:
                self.p.kill()
        self.log.close()

' >"$LINK_RUN/portable_links.py"
printf '%s' '
from pathlib import Path
import json
import os
import shutil
import sqlite3
import statistics
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).parent))
from portable_links import Daemon, cpu

root = Path(os.environ["LINK_RUN"])
project = sys.argv[1]
src = root / project
rows = {}


def run(condition, rep, side):
    os.environ["CACHE_STATE"] = condition
    case = root / f"{condition}-{rep}-{side}"
    cache = root / f"{condition}-{rep}-{side}-cache"
    seed = root / "warm-export-cache"
    subprocess.run(["cp", "-cR", str(seed), str(cache)], check=True)
    os.environ["GOCACHE"] = str(cache)
    print("CACHE", condition, rep, side, shutil.disk_usage(root).free // (1024*1024), flush=True)
    binary = "base" if side == "control" else side
    d = Daemon(case, str(root / "bin" / binary), 29671, [("main", src)])
    try:
        log_rows = {}
        for file in (d.root / "daemon.log", d.root / "stdout.txt"):
            if not file.exists():
                continue
            for line in file.read_text(errors="replace").splitlines():
                try:
                    record = json.loads(line)
                    if isinstance(record, dict):
                        log_rows[record.get("ts"), record.get("msg")] = record
                except ValueError:
                    pass
        logs = [r for (stamp, _), r in log_rows.items()
                if isinstance(stamp, (int, float)) and stamp >= d.track_wall_start]
        done = [r for r in logs if r.get("msg") == "go-types: package load done" and r.get("scope") == "full"]
        ahead = [r for r in logs if r.get("msg") == "go-types: module sources read ahead"]
        assert len(done) == 1, (condition, side, rep, done)
        assert bool(ahead) == (side == "trial"), (condition, side, rep, ahead)
        peak = d.peak_kib
        assert peak > 0
        with sqlite3.connect(d.store.resolve().as_uri() + "?mode=ro", uri=True, timeout=60) as graph:
            dependency_edges = graph.execute("SELECT COUNT(*) FROM edges WHERE view_gen=0 AND kind=?", ("depends_on_module",)).fetchone()[0]
        assert dependency_edges > 0
        point = {
            "track_seconds": d.track_seconds,
            "daemon_cpu_seconds": cpu(d.p.pid)[0],
            "compiler_ready_seconds": done[0]["ts"] - d.track_wall_start,
            "peak_mib": peak / 1024,
            "package_load_seconds": done[0]["elapsed"],
            "metadata_index_ms": done[0]["index_ms"],
            "read_ahead_ms": done[0].get("read_ahead_ms", 0),
            "dependency_edges": dependency_edges,
        }
        queued = [r["queued"] for r in logs if r.get("msg") == "go-types: admission gate acquired after queueing"]
        point["admission_queue_seconds"] = queued if queued else "<5 per pass"
        print("SAMPLE", project, condition, rep, side, json.dumps(point, sort_keys=True), flush=True)
        rows[condition, rep, side] = point
    finally:
        d.stop()
    shutil.rmtree(case)
    shutil.rmtree(cache)


orders = (("base", "trial"), ("base", "control"), ("trial", "base"))
for rep, order in enumerate(orders):
    for side in order:
        run("cold", rep, side)
    other = "trial" if "trial" in order else "control"
    base, comparison = (rows["cold", rep, side] for side in ("base", other))
    assert base["dependency_edges"] == comparison["dependency_edges"], (base, comparison)
    print("COLD PAIR", project, rep, order, json.dumps({
        name: round(comparison[name] / base[name], 4)
        for name in ("track_seconds", "compiler_ready_seconds", "package_load_seconds", "peak_mib", "daemon_cpu_seconds")
    }), flush=True)
print("RESULT all primary whole-module trials reached their cache and compiler controls", flush=True)
' >"$LINK_RUN/measure_source_load.py"
project=gortex-src
repo=zzet/gortex
pin=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
fixture "$project" "$repo" "$pin"
mkdir "$LINK_RUN/warm-export-cache"
(cd "$LINK_RUN/$project" && GOCACHE="$LINK_RUN/warm-export-cache" go list -trimpath -buildvcs=false -deps -export ./... > "$LINK_RUN/exported.txt")
test -s "$LINK_RUN/exported.txt"
python3 -I "$LINK_RUN/measure_source_load.py" "$project"
