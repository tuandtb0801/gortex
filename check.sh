#!/bin/bash
set -euo pipefail
if [ "$PART" = 1 ]; then
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
export LINK_RUN="$RUNNER_TEMP/go-source-index-gate"
mkdir -p "$LINK_RUN/bin"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
test "$(git rev-parse HEAD^)" = "$base"
git worktree add -q --detach "$LINK_RUN/base" "$base"
(cd "$LINK_RUN/base" && go build -trimpath -buildvcs=false -o "$LINK_RUN/bin/base" ./cmd/gortex/)
cp "$LINK_RUN/bin/base" "$LINK_RUN/bin/trial"
cmp "$LINK_RUN/bin/base" "$LINK_RUN/bin/trial"
shasum -a 256 "$LINK_RUN/bin/base" "$LINK_RUN/bin/trial"
printf "%s\n" "MATCHED identical main binaries"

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
    d = Daemon(case, str(root / "bin" / side), 29671, [("main", src)])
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
        assert not ahead, (condition, side, rep, ahead)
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


part = int(os.environ["PART"])
condition, samples = ("cold", range(2))
for condition, repeats in ((condition, samples),):
    for rep in repeats:
        order = ("base", "trial") if rep % 2 == 0 else ("trial", "base")
        for side in order:
            run(condition, rep, side)
        b, c = (rows[condition, rep, side] for side in ("base", "trial"))
        assert b["dependency_edges"] == c["dependency_edges"], (b, c)
        print("PAIR", project, condition, rep, json.dumps({
            name: round(c[name] / b[name], 4)
            for name in ("track_seconds", "compiler_ready_seconds", "package_load_seconds", "peak_mib")
        }), flush=True)
    for name in ("track_seconds", "compiler_ready_seconds", "package_load_seconds", "peak_mib"):
        b, c = (statistics.median(rows[condition, rep, side][name] for rep in repeats)
                for side in ("base", "trial"))
        print("MEDIAN", project, condition, name, round(b, 4), round(c, 4), flush=True)
print("RESULT all primary whole-module trials reached their cache and compiler controls", flush=True)
' >"$LINK_RUN/measure_source_load.py"
project=gortex-src
repo=zzet/gortex
pin=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
fixture "$project" "$repo" "$pin"
(cd "$LINK_RUN/$project" && go list -trimpath -buildvcs=false -deps -export ./... > "$LINK_RUN/exported.txt")
python3 -I "$LINK_RUN/measure_source_load.py" "$project"
else
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
export LINK_RUN="$RUNNER_TEMP/go-source-linked-replay"
mkdir -p "$LINK_RUN/bin"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
test "$(git rev-parse HEAD^)" = "$base"
git worktree add -q --detach "$LINK_RUN/base" "$base"
(cd "$LINK_RUN/base" && go build -trimpath -buildvcs=false -o "$LINK_RUN/bin/base" ./cmd/gortex/)
cp "$LINK_RUN/bin/base" "$LINK_RUN/bin/trial"
cmp "$LINK_RUN/bin/base" "$LINK_RUN/bin/trial"
shasum -a 256 "$LINK_RUN/bin/base" "$LINK_RUN/bin/trial"
printf "%s\n" "MATCHED identical main binaries"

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
printf '%s' 'import os, shutil, subprocess, sys, time, urllib.request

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
        self.wait(lambda: subprocess.run([binary, '"'"'track'"'"', '"'"'--loading-wait'"'"', '"'"'30m'"'"', str(self.repo)], cwd=self.repo, env=self.env,
                                         stdout=subprocess.DEVNULL, stderr=self.log).returncode == 0, '"'"'the repository could not be tracked'"'"')
        self.settle(15)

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
printf '%s' 'from datetime import datetime, timedelta, timezone
from pathlib import Path
import json, math, os, queue, shutil, subprocess, sys, threading, time

class Mcp:
    def __init__(self, cwd, exe, scope, errors):
        self.err = open(errors / f'"'"'mcp-{time.monotonic_ns()}.err'"'"', '"'"'wb'"'"')
        self.p = subprocess.Popen([str(exe), '"'"'mcp'"'"', '"'"'--proxy'"'"'], cwd=cwd, env={**scope, '"'"'GORTEX_TOOLS'"'"': '"'"'full'"'"'}, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.err,
                                  encoding='"'"'utf-8'"'"', errors='"'"'replace'"'"', bufsize=1)
        self.n, self.got = 0, queue.Queue()
        threading.Thread(target=self.read, daemon=True).start()
        self.ask('"'"'initialize'"'"', {'"'"'protocolVersion'"'"': '"'"'2025-06-18'"'"', '"'"'capabilities'"'"': {}, '"'"'clientInfo'"'"': {'"'"'name'"'"': '"'"'gate-test'"'"', '"'"'version'"'"': '"'"'1.0'"'"'}})
        self.send({'"'"'jsonrpc'"'"': '"'"'2.0'"'"', '"'"'method'"'"': '"'"'notifications/initialized'"'"'})

    def read(self):
        for line in self.p.stdout:
            try:
                m = json.loads(line)
            except ValueError:
                continue
            if isinstance(m, dict) and '"'"'method'"'"' not in m:
                self.got.put(m)

    def send(self, o):
        self.p.stdin.write(json.dumps(o) + '"'"'\n'"'"')
        self.p.stdin.flush()

    def ask(self, method, params, timeout=90):
        self.n += 1
        self.send({'"'"'jsonrpc'"'"': '"'"'2.0'"'"', '"'"'id'"'"': self.n, '"'"'method'"'"': method, '"'"'params'"'"': params})
        end = time.time() + timeout
        while time.time() < end:
            try:
                m = self.got.get(timeout=1)
            except queue.Empty:
                if self.p.poll() is not None:
                    break
                continue
            if m.get('"'"'id'"'"') == self.n:
                return m
        return {'"'"'error'"'"': {'"'"'message'"'"': '"'"'no answer in time'"'"', '"'"'exit'"'"': self.p.poll()}}

    def tool(self, name, args, timeout=90, require_fresh_receipt=False):
        m = self.ask('"'"'tools/call'"'"', {'"'"'name'"'"': name, '"'"'arguments'"'"': args}, timeout)
        if '"'"'error'"'"' in m:
            return True, json.dumps(m['"'"'error'"'"'])
        r = m.get('"'"'result'"'"', {})
        t = '"'"'\n'"'"'.join(c.get('"'"'text'"'"', '"'"''"'"') for c in r.get('"'"'content'"'"', []) if c.get('"'"'type'"'"') == '"'"'text'"'"')
        if require_fresh_receipt and not r.get('"'"'isError'"'"'):
            parsed = r.get('"'"'structuredContent'"'"', {})
            if t:
                try:
                    parsed = json.loads(t)
                except ValueError:
                    pass
            fresh = r.get('"'"'_meta'"'"', {}).get('"'"'freshness'"'"', {}) or parsed.get('"'"'freshness'"'"', {})
            if fresh.get('"'"'fresh'"'"') is not True:
                return True, '"'"'freshness receipt not current: '"'"' + json.dumps(fresh)
        return bool(r.get('"'"'isError'"'"')), t or json.dumps(r.get('"'"'structuredContent'"'"', r))

    def close(self):
        try:
            self.p.stdin.close()
            self.p.wait(10)
        except Exception:
            self.p.kill()
        self.err.close()



' >"$LINK_RUN/mcp_client.py"
printf '%s' '
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import os
import shutil
import signal
import statistics
import threading
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).parent))
from portable_links import Daemon
from mcp_client import Mcp

root = Path(os.environ["LINK_RUN"])
src = root / "client-go"
go_file = Path("rest/config.go")
assert (src / go_file).is_file()
assert sys.platform == "darwin"
count = 8


def read_marker(d, package_root, marker, t0):
    client = Mcp(package_root, d.binary, d.env, d.root)
    try:
        until = time.monotonic() + 1440
        ident = f"repo/{go_file.as_posix()}::{marker}"
        params = {"id": ident, "format": "json",
                  "view": {"kind": "worktree", "path": str(package_root)}, "require_exact": True}
        while time.monotonic() < until:
            error, data = client.tool("get_callers", params, timeout=30)
            if not error:
                row = json.loads(data)
                view = row.get("freshness", {}).get("actual_view", "")
                linked = any(e.get("to") == ident and e.get("from", "").endswith(f"::Call{marker}")
                             for e in row.get("edges", []))
                if view.startswith("worktree:") and linked:
                    result = (package_root.name, marker, time.monotonic() - t0)
                    print("EXACT", *result, flush=True)
                    return result
            time.sleep(.5)
        raise RuntimeError(f"current explicit checkout result did not arrive: {package_root.name} {data[:900]}")
    finally:
        client.close()


def phases(d):
    rows = []
    for p in (d.root / "stdout.txt", d.root / "daemon.log"):
        if p.is_file():
            for line in p.read_text(errors="replace").splitlines():
                try:
                    row = json.loads(line)
                    if isinstance(row, dict):
                        rows.append(row)
                except ValueError:
                    pass
    return {(r.get("ts"), r.get("msg")): r for r in rows}



def cool():
    assert os.environ.get("GITHUB_ACTIONS") == "true"
    assert os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
    subprocess.run(["sync"], check=True)
    if sys.platform == "linux":
        subprocess.run(["sudo", "-n", "sh", "-c", "echo 3 > /proc/sys/vm/drop_caches"], check=True)
    elif sys.platform == "darwin":
        subprocess.run(["sudo", "-n", "/usr/sbin/purge"], check=True)
    else:
        raise RuntimeError(f"unknown page-cache control for {sys.platform}")


def peak_rss(pid, stop, highest):
    while not stop.is_set():
        try:
            if sys.platform == "linux":
                row = Path(f"/proc/{pid}/status").read_text().splitlines()
                rss = next(int(line.split()[1]) for line in row if line.startswith("VmRSS:"))
            else:
                rss = int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True).strip())
            highest[0] = max(highest[0], rss)
        except (OSError, ValueError, StopIteration, subprocess.CalledProcessError):
            pass
        stop.wait(.2)


def run(side, pair):
    run_root = root / f"case-{side}-{pair}"
    d = Daemon(run_root, str(root / "bin" / side), 29671, [("main", src)])
    old = set(phases(d))
    targets = []
    paused = False
    highest = [0]
    stop = threading.Event()
    sampler = None
    try:
        # The primary already has a ready graph. Pause only this disposable
        # daemon while the linked sources are prepared and their cache is reset.
        os.kill(d.p.pid, signal.SIGSTOP)
        paused = True
        for i in range(count):
            branch = f"validation/{i}"
            checkout = run_root / f"checkout-{i}"
            d.git("worktree", "add", "-q", "-b", branch, str(checkout))
            marker = f"ValidationCheckoutMarker{i}"
            mod = checkout / "go.mod"
            mod.write_text(mod.read_text() + f"\n// linked checkout validation {i}\n")
            target = checkout / go_file
            target.write_text(target.read_text()
                              + f"\nfunc {marker}() int {{ return {i} }}\n"
                              + f"func Call{marker}() int {{ return {marker}() }}\n")
            d.git("-C", str(checkout), "add", "go.mod", str(go_file))
            d.git("-C", str(checkout), "commit", "-qm", branch)
            targets.append((checkout, marker))
        qualified = []
        for checkout, _ in targets:
            begun = time.monotonic()
            outcome = subprocess.run(["go", "list", "-deps", "-export", "-f", "{{.Export}}", "./..."],
                                     cwd=checkout, env={**d.env, "GOPROXY": "off"},
                                     text=True, capture_output=True, timeout=360)
            assert outcome.returncode == 0, (checkout.name, outcome.stderr[-500:])
            exports = {item for item in outcome.stdout.splitlines() if item and Path(item).is_file()}
            assert len(exports) > 200, (checkout.name, len(exports))
            qualified.append(len(exports))
            print("EXPORT PREPARED", pair, side, checkout.name, len(exports), round(time.monotonic()-begun,3), flush=True)
        assert len(set(qualified)) == 1, qualified
        cool()
        t0 = time.monotonic()
        sampler = threading.Thread(target=peak_rss, args=(d.p.pid, stop, highest), daemon=True)
        sampler.start()
        os.kill(d.p.pid, signal.SIGCONT)
        paused = False
        with ThreadPoolExecutor(max_workers=count) as pool:
            jobs = [pool.submit(read_marker, d, p, sym, t0) for p, sym in targets]
            completed = [f.result()[2] for f in jobs]
        d.settle(15)
        events = [r for key, r in phases(d).items() if key not in old]
        full = [r for r in events if r.get("msg") == "go-types: package load done" and r.get("scope") == "full"]
        reads = [r for r in events if r.get("msg") == "go-types: module sources read ahead"]
        assert len(full) == count, (side, count, len(full))
        assert not reads, (side, count, len(reads))
        assert highest[0] > 0
        waits = [r["queued"] for r in events if r.get("msg") == "go-types: admission gate acquired after queueing"]
        result = {
            "worktrees": count,
            "graph_answer_median_seconds": statistics.median(completed),
            "graph_answer_p95_seconds": sorted(completed)[-1],
            "last_answer_seconds": max(completed),
            "peak_rss_mib": highest[0] / 1024,
            "load_seconds": [r["elapsed"] for r in full],
            "metadata_index_ms": [r["index_ms"] for r in full],
            "read_ahead_ms": [r.get("read_ahead_ms", 0) for r in full],
            "logged_admission_wait_seconds": waits,
        }
        print("SAMPLE", pair, side, json.dumps(result, sort_keys=True), flush=True)
    finally:
        if paused:
            os.kill(d.p.pid, signal.SIGCONT)
        stop.set()
        if sampler is not None:
            sampler.join(2)
        d.stop()
    shutil.rmtree(run_root)
    return result


for pair, order in enumerate((("base", "trial"), ("trial", "base")), 1):
    rows = {side: run(side, pair) for side in order}
    b, c = rows["base"], rows["trial"]
    ratios = {name: round(c[name] / b[name], 4)
              for name in ("graph_answer_median_seconds", "graph_answer_p95_seconds", "peak_rss_mib")}
    print("PAIR", pair, count, json.dumps(ratios, sort_keys=True), flush=True)
print("RESULT all linked whole-module pairs reached an exact view", flush=True)
' >"$LINK_RUN/measure_linked_source_load.py"
project=client-go
fixture "$project" kubernetes/client-go d033c497ffef47be9b4f81abde5c3d94dd78089a
(cd "$LINK_RUN/$project" && go list -trimpath -buildvcs=false -deps -export ./... > "$LINK_RUN/exported.txt")
python3 -I "$LINK_RUN/measure_linked_source_load.py"
fi
