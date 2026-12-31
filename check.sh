#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
export LINK_RUN="$RUNNER_TEMP/linked-contract-progress"
mkdir -p "$LINK_RUN/bin"
test "$(git rev-parse HEAD^)" = 59dac01f89f492b1c5be22ef3a1e0504fe8f1221
kid=ed0f7dd327c2ea06f06f9378cec67d682f5c6033
git fetch -q origin +refs/pull/3680/head:refs/remotes/pr/3680
test "$(git rev-parse refs/remotes/pr/3680)" = "$kid"
test "$(git rev-parse "$kid^{tree}")" = e14442ea47d4d315f9c74ecc8bc51675fd01126c
git worktree add -q --detach "$LINK_RUN/exact" "$kid"
(cd "$LINK_RUN/exact" && go build -trimpath -buildvcs=false -o "$LINK_RUN/bin/gortex" ./cmd/gortex/)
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
fixture gortex-src zzet/gortex 59dac01f89f492b1c5be22ef3a1e0504fe8f1221
printf '%s' 'from pathlib import Path
import json
import os
import re
import sqlite3
import sys
import time

sys.path.insert(0, str(Path(__file__).parent))
from portable_links import Daemon
from mcp_client import Mcp

root = Path(os.environ["LINK_RUN"])
src = root / "gortex-src"
source = "internal/server/handler.go"
symbol = "repo/" + source + "::Handler.ServeHTTP"
normal = "/v1/health"
changed = "/v1/health-validation"
d = Daemon(root / "state", str(root / "bin/gortex"), 29685, [("fixture", src)])
clients = []

def emit(*values):
    print(*values, flush=True)

def query(client, name, args):
    t0 = time.monotonic()
    reply = client.ask("tools/call", {"name": name, "arguments": args}, timeout=120)
    dt = time.monotonic() - t0
    result = reply.get("result") or {}
    content = result.get("content") or []
    text = content[0].get("text", "") if content else ""
    if reply.get("error") or result.get("isError"):
        return False, dt, {}, reply.get("error") or text
    try:
        data = json.loads(text)
    except ValueError:
        data = {}
    freshness = result.get("_meta", {}).get("freshness", {}) or data.get("freshness", {})
    return True, dt, freshness, data

def route_id(work):
    with sqlite3.connect(d.store.resolve().as_uri() + "?mode=ro", uri=True, timeout=30) as c:
        return c.execute("SELECT c.checkout_id, r.state FROM checkout_routes r JOIN checkouts c USING(checkout_id) WHERE c.root_path=?", (str(work.resolve()),)).fetchone()

def exact(checkout, fresh):
    return fresh.get("fresh") is True and fresh.get("exact") is True and str(fresh.get("actual_view", "")).endswith(checkout)

def worktree(label):
    work = d.root / label
    d.git("worktree", "add", "-q", "-b", label, str(work))
    client = Mcp(work, d.binary, d.env, d.root)
    clients.append(client)
    t0 = time.monotonic()
    known = None
    while time.monotonic() - t0 < 180:
        row = route_id(work)
        if row:
            known = row[0]
            args = {"id": symbol, "depth": 1, "format": "json", "require_exact": True,
                    "require_fresh": True, "view": {"kind": "worktree", "checkout_id": known}}
            ok, dt, fresh, data = query(client, "get_callers", args)
            emit("VIEW", label, round(time.monotonic() - t0, 3), row, ok, fresh)
            if ok and exact(known, fresh):
                return work, client, known
        else:
            query(client, "search_symbols", {"query": "Handler", "limit": 1})
        time.sleep(3)
    raise RuntimeError(("no independent current worktree route", label, known))

def read_routes(label, client, checkout, first, watch_for):
    t0 = time.monotonic()
    view = {"kind": "worktree", "checkout_id": checkout}
    args = {"kind": "routes", "format": "json", "output": {"max_bytes": 100000},
            "options": {"path": first}, "require_exact": True, "require_fresh": True, "view": view}
    attempts = 0
    counts = []
    cold = label in ("donor-first", "recipient-first-after-complete-donor")
    while time.monotonic() - t0 < 260:
        attempts += 1
        ok, dt, fresh, data = query(client, "analyze", args)
        if ok:
            routes = data.get("routes", [])
            picked = [row for row in routes if row.get("path") == first]
            emit("READ", label, attempts, round(dt, 3), round(time.monotonic()-t0, 3), fresh,
                 "matches", len(picked), "required", watch_for)
            if exact(checkout, fresh) and bool(picked) == watch_for:
                if cold:
                    assert counts and any(done > 0 for done, _ in counts), (label, counts)
                    assert len({total for _, total in counts}) == 1, (label, counts)
                    assert all(before <= after for (before, _), (after, _) in zip(counts, counts[1:])), (label, counts)
                    emit("PROGRESS VERIFIED", label, counts)
                return
        else:
            refusal = str(data)
            emit("REFUSAL", label, attempts, round(dt, 3), round(time.monotonic()-t0, 3), refusal)
            if cold and "required_capability_incomplete" in refusal:
                assert not re.search(r"retry after +[0-9]", refusal), refusal
                found = re.search(r"(\d+) of (\d+) files read after", refusal)
                if found:
                    done, total = map(int, found.groups())
                    assert 0 <= done <= total, refusal
                    counts.append((done, total))
        time.sleep(4)
    raise RuntimeError(("contract route not proved", label, checkout, first))

def events():
    keys = ("ts","msg","checkout","actor","job","mode","trigger","outcome","elapsed","reason","targets",
            "files_done","files_total","files","source_reads","published","extract","extract_count")
    seen = set()
    for file in ("daemon.log", "stdout.txt"):
        item = d.root / file
        if not item.exists():
            continue
        for line in item.read_text(errors="replace").splitlines():
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if entry.get("msg") not in ("contract analysis job started", "contract analysis job", "contract delta plan"):
                continue
            text = json.dumps({key: entry[key] for key in keys if key in entry},sort_keys=True)
            if text not in seen:
                emit("EVENT", text)
                seen.add(text)

try:
    donor, c1, id1 = worktree("donor")
    read_routes("donor-first", c1, id1, normal, True)
    receiver, c2, id2 = worktree("recipient")
    assert id1 != id2
    read_routes("recipient-first-after-complete-donor", c2, id2, normal, True)
    target = receiver / source
    original = target.read_text()
    old_literal = chr(34) + "GET " + normal + chr(34)
    new_literal = chr(34) + "GET " + changed + chr(34)
    assert original.count(old_literal) == 1
    temp = d.root / "tmp" / "new-source"
    temp.write_text(original.replace(old_literal, new_literal))
    os.replace(temp, target)
    read_routes("recipient-after-edit", c2, id2, changed, True)
    read_routes("recipient-old-path-removed", c2, id2, normal, False)
    read_routes("donor-still-unchanged", c1, id1, normal, True)
    emit("RESULT exact separate first uses and one warm route move")
finally:
    events()
    for client in clients:
        client.close()
    d.stop()
' >"$LINK_RUN/linked-contract.py"
python3 -I "$LINK_RUN/linked-contract.py"
