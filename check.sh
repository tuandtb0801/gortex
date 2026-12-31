#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
export LINK_RUN="$RUNNER_TEMP/document-links"
mkdir -p "$LINK_RUN/bin" "$LINK_RUN/git-fixture"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
pin=c72bf20760cc31ae6053bb5a838fda014b0c4faa
git fetch -q origin +refs/pull/3337/head:refs/remotes/pr/3337
test "$(git rev-parse refs/remotes/pr/3337)" = "$pin"
for side in base trial; do git worktree add -q --detach "$LINK_RUN/$side" "$base"; done
git -C "$LINK_RUN/trial" -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$pin"
test "$(git -C "$LINK_RUN/trial" rev-parse HEAD^{tree})" = 829f44ada7c492ac4897af935467af415a7a92c1
for side in base trial; do
  (cd "$LINK_RUN/$side" && go build -trimpath -buildvcs=false -o "$LINK_RUN/bin/$side" ./cmd/gortex/)
done
release=$((14+PART))
for release in "$release"; do
    download="$LINK_RUN/release$release"
    asset=gortex_linux_amd64.tar.gz
    mkdir -p "$download"
    prefix="https://github.com/zzet/gortex/releases/download/v0.64.$release"
    curl -fsSL --retry 2 "$prefix/$asset" -o "$download/$asset"
    curl -fsSL --retry 2 "$prefix/checksums.txt" -o "$download/checksums.txt"
    (cd "$download" && grep -F "$asset" checksums.txt | sha256sum -c - && tar -xzf "$asset")
    binary=$(find "$download" -type f -name gortex -print)
    test -x "$binary"
    printf -v "LINK_RELEASE$release" "%s" "$binary"
    export "LINK_RELEASE$release"
done
fixture=a52a24e03c8c711f1d5e252fba78f9276908129b
curl -fsSL --retry 2 "https://codeload.github.com/git/git/tar.gz/$fixture" -o "$LINK_RUN/fixture.tgz"
gzip -dc "$LINK_RUN/fixture.tgz" > "$LINK_RUN/fixture.tar"
test "$(git get-tar-commit-id < "$LINK_RUN/fixture.tar")" = "$fixture"
tar -xf "$LINK_RUN/fixture.tar" --strip-components=1 -C "$LINK_RUN/git-fixture"
test -f "$LINK_RUN/git-fixture/parse-options.c"
test -f "$LINK_RUN/git-fixture/Documentation/technical/api-parse-options.txt"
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
                        GORTEX_DAEMON_LOGFILE=str(root / '"'"'daemon.log'"'"'), GORTEX_POTION_DOWNLOAD='"'"'0'"'"', GORTEX_DAEMON_HTTP_TOKEN='"'"'trial-only'"'"')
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
printf '%s' 'from pathlib import Path
import json, os, shutil, sqlite3, subprocess, sys, time, urllib.request
sys.path.insert(0,str(Path(__file__).parent))
import portable_links as L

root=Path(os.environ['"'"'LINK_RUN'"'"']); src=root/'"'"'git-fixture'"'"'
port=29563
primary='"'"'review_content_target.c'"'"'
changed='"'"'review_content_other.c'"'"'
doc='"'"'Documentation/review-content-link.txt'"'"'
name='"'"'communityResolveContent'"'"'
ordinary='"'"'int communityUnrelated(void) { return 1; }\n'"'"'
duplicate=f'"'"'int {name}(void) {{ return 2; }}\n'"'"'
brief=f'"'"'The {name}() function provides a review witness.\n'"'"'
qualified=brief+f'"'"'See {primary} for that implementation.\n'"'"'
(src / primary).write_text(f'"'"'int {name}(void) {{ return 1; }}\n'"'"')
(src / changed).write_text(ordinary)
(src / doc).write_text(brief)


def start(d):
    d.log=open(d.root/'"'"'stdout.txt'"'"','"'"'a'"'"')
    d.p=subprocess.Popen([d.binary,'"'"'daemon'"'"','"'"'start'"'"','"'"'--backend-path'"'"',str(d.store),'"'"'--http-addr'"'"',f'"'"'127.0.0.1:{port}'"'"'],cwd=d.root,env=d.env,stdin=subprocess.DEVNULL,stdout=d.log,stderr=subprocess.STDOUT)
    d.wait(lambda: urllib.request.urlopen(urllib.request.Request(f'"'"'http://127.0.0.1:{port}/v1/health'"'"',headers={'"'"'Authorization'"'"':'"'"'Bearer trial-only'"'"'}),timeout=10).status==200,'"'"'restart did not answer'"'"')


def snapshot(d):
    d.settle(10)
    with sqlite3.connect(d.store.resolve().as_uri()+'"'"'?mode=ro'"'"',uri=True,timeout=60) as con:
        owe=con.execute('"'"'SELECT count(*) FROM repo_work_outstanding'"'"').fetchone()[0]
        if owe:
            time.sleep(8)
            d.settle(12)
            owe=con.execute('"'"'SELECT count(*) FROM repo_work_outstanding'"'"').fetchone()[0]; assert owe==0, f'"'"'owed: {owe}'"'"'
        rows=set(con.execute("SELECT f.text, t.text, e.kind, e.line FROM edges e JOIN symbol_ids f ON f.key=e.from_key JOIN symbol_ids t ON t.key=e.to_key WHERE e.kind IN ('"'"'motivates'"'"', '"'"'cross_repo_motivates'"'"') AND e.view_gen=0"))
    return rows


def save(d,file,text):
    tmp=d.root/'"'"'tmp'"'"'/'"'"'next'"'"'
    tmp.write_text(text)
    os.replace(tmp,d.repo/file)
    time.sleep(2)
    assert (d.repo/file).read_text()==text
    return snapshot(d)


def witness(rows):
    return {r for r in rows if doc+'"'"'::'"'"' in r[0] and (primary+'"'"'::'"'"'+name in r[1] or changed+'"'"'::'"'"'+name in r[1])}


def fresh(binary,side,label,other,body):
    (src/changed).write_text(other)
    (src/doc).write_text(body)
    d=L.Daemon(root/(side+'"'"'-fresh-'"'"'+label),binary,port,[('"'"'main'"'"',src)])
    try: return snapshot(d)
    finally: d.stop()


def docs(rows):
    return [r for r in rows if "Documentation/technical/api-parse-options.txt" in r[0]]

def false_perl(rows):
    return [r for r in docs(rows) if "perl/FromCPAN/Error.pm::" in r[1] and r[1].endswith("value")]

release = int(os.environ["PART"]) + 14

def describe(state, rows, wanted):
    print("UPGRADE", release, state, "total", len(rows), "upstream", len(docs(rows)),
          "synthetic", len(witness(rows)), "false-perl", false_perl(rows),
          "missing", len(wanted - rows), "extra", len(rows - wanted), flush=True)
    for row in sorted(wanted - rows)[:4]:
        print("MISSING", state, *row, flush=True)

trial = str(root / "bin/trial")
expected = fresh(trial, "trial", "expected", ordinary, brief)
assert len(witness(expected)) == 1 and docs(expected) and not false_perl(expected)
from mcp_client import Mcp

path = "parse-options.c"
original = (src / path).read_bytes()
(src / path).unlink()
try:
    expected_away = fresh(trial, "trial", "expected-away", ordinary, brief)
finally:
    (src / path).write_bytes(original)
assert expected != expected_away
d = L.Daemon(root / f"previous-{release}", os.environ[f"LINK_RELEASE{release}"],
             port, [("main", src)])
try:
    before = snapshot(d)
    d.stop()
    d.binary = trial
    start(d)
    upgraded = snapshot(d)
    describe("fresh-receipt-before-request", upgraded, expected)
    assert before == upgraded, (len(before), len(upgraded))
    d.env["GORTEX_TOOLS"] = "full"
    client = Mcp(d.repo, d.binary, d.env, d.root)
    try:
        begin = time.monotonic()
        reply = client.ask("tools/call", {"name": "index_repository",
                            "arguments": {"path": str(d.repo)}}, timeout=600)
        result = reply.get("result") or {}
        print("FULL INDEX", round(time.monotonic()-begin,3), json.dumps(reply)[:600], flush=True)
        assert not reply.get("error") and not result.get("isError") and result.get("content"), reply
    finally:
        client.close()
    states = {}
    states["full"] = snapshot(d)
    target = d.repo / path
    assert target.read_bytes() == original
    target.unlink()
    time.sleep(3)
    states["deleted"] = snapshot(d)
    tmp = d.root / "tmp" / "restore-source"
    tmp.write_bytes(original)
    os.replace(tmp,target)
    time.sleep(3)
    states["restored"] = snapshot(d)
    d.stop()
    start(d)
    states["restart"] = snapshot(d)
    for state, rows in states.items():
        wanted = expected_away if state == "deleted" else expected
        describe(state, rows, wanted)
        assert rows == wanted and not false_perl(rows), (release, state, len(rows), len(wanted))
finally:
    d.stop()
print("RESULT upgrade then explicit full index and real source delete/restore/restart",flush=True)
' >"$LINK_RUN/doc-relink.py"
python3 -I "$LINK_RUN/doc-relink.py"
