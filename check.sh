#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
export LINK_RUN="$RUNNER_TEMP/route-paging"
mkdir -p "$LINK_RUN"
test "$(git rev-parse HEAD^)" = 59dac01f89f492b1c5be22ef3a1e0504fe8f1221
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
pin=4d609b2128903f5fbea1ecd249e1ef1fc82600f0
guard=adced69f87a0b52370da4c259f7b0c96e779cb5d
git fetch -q origin +refs/pull/3678/head:refs/remotes/pr/3678
test "$(git rev-parse refs/remotes/pr/3678)" = "$pin"
git worktree add -q --detach "$LINK_RUN/trial" "$base"
git -C "$LINK_RUN/trial" -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$pin"
test "$(git -C "$LINK_RUN/trial" rev-parse HEAD^{tree})" = 71fba953059b762274b10cdf18b3c42fce92aaa6
if [ "$PART" = 2 ]; then
  git fetch -q origin +refs/pull/3677/head:refs/remotes/pr/3677
  test "$(git rev-parse refs/remotes/pr/3677)" = "$guard"
  git -C "$LINK_RUN/trial" -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$guard"
  test "$(git -C "$LINK_RUN/trial" rev-parse HEAD^{tree})" = c191d9b3cfeb4d2f1d16b8ab3d93c0b50e327bec
  export GORTEX_TOOL_ARG_GUARD=reject
fi
(cd "$LINK_RUN/trial" && go build -trimpath -buildvcs=false -o "$LINK_RUN/gortex" ./cmd/gortex/)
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
        self.env["GORTEX_TOOL_ARG_GUARD"] = os.environ.get("GORTEX_TOOL_ARG_GUARD", "warn")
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
        self.p = subprocess.Popen([str(exe), '"'"'mcp'"'"', '"'"'--proxy'"'"'], cwd=cwd, env={**scope, '"'"'GORTEX_TOOLS'"'"': '"'"'facade-v1'"'"'}, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.err,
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
printf %s 'from pathlib import Path
import json
import os
import re
import sys

root=Path(os.environ["LINK_RUN"])
sys.path.insert(0,str(root))
from portable_links import Daemon
from mcp_client import Mcp

repo=root/"fixture"
repo.mkdir()
(repo/"go.mod").write_text("module example.test/routepaging\n\ngo 1.27.3\n")
source="package fixture\nimport \"net/http\"\nfunc Handle(w http.ResponseWriter, r *http.Request) {}\n"
for index in (0,1):
    lines=[source if index==0 else "package fixture\nimport \"net/http\"\n",
           f"func Routes{index}(mux *http.ServeMux) {{"]
    lines.extend(f'"'"'mux.HandleFunc("GET /catalog/{i:03d}", Handle)'"'"' for i in range(index*80,(index+1)*80))
    lines.extend(['"'"'mux.HandleFunc("GET /same", Handle)'"'"',"}"])
    (repo/f"routes{index}.go").write_text("\n".join(lines)+"\n")

d=Daemon(root/"state",str(root/"gortex"),29474,[("main",repo)])
m=Mcp(d.repo,d.binary,d.env,d.root)

def response(case,args):
    error,text=m.tool("analyze",{"kind":"routes",**args},timeout=15)
    print("REQUEST",case,error,len(text.encode()),text[:230],flush=True)
    return error,text

def rows_of(fmt, text):
    if fmt == "json":
        result=json.loads(text)
        rows=[(r["file"],r["line"],r["route"]) for r in result["routes"]]
        return rows,result.get("next_cursor"),result.get("total")
    if fmt == "gcx":
        head,*rows=[line for line in text.splitlines() if line]
        assert head.startswith("GCX1"), head
        count=re.search(r"\brows=(\d+)",head)
        assert count and int(count[1]) == len(rows), (head,len(rows))
        cursor=re.search(r"\bnext_cursor=(\S+)",head)
        total=re.search(r"\btotal=(\d+)",head)
        return rows,cursor[1] if cursor else None,int(total[1]) if total else None
    tail=re.search(r"truncated \((\d+) total, next_cursor=(\S+)\)",text)
    rows=[line for line in text.splitlines() if line.startswith("http ")]
    return rows,tail[2] if tail else None,int(tail[1]) if tail else None

def output(fmt,value,unit="max_bytes",limit=None,cursor=None):
    value={unit:value}
    if fmt == "compact":
        value["compact"]=True
    else:
        value["format"]=fmt
    if limit is not None:
        value["limit"]=limit
    if cursor:
        value["cursor"]=cursor
    return {"output":value}

def compare(fmt,limit,budget,unit="max_bytes"):
    label=f"{fmt}/{limit}/{unit}/{budget}"
    error,text=response(label+"/whole",output(fmt,400000))
    assert not error, (label,text)
    expected,_,_=rows_of(fmt,text)
    assert len(expected)==162, (label,len(expected))
    cursor=None
    seen=set()
    pages=[]
    overflow=[]
    for _ in range(220):
        error,text=response(label,output(fmt,budget,unit,limit,cursor))
        assert not error, (label,text)
        if unit=="max_bytes" and len(text.encode())>budget:
            overflow.append(len(text.encode())-budget)
        rows,next_cursor,total=rows_of(fmt,text)
        if limit is not None:
            assert len(rows)<=limit, (label,len(rows))
        pages.extend(rows)
        if not next_cursor:
            break
        assert rows and total==162 and next_cursor not in seen, (label,total,next_cursor)
        seen.add(next_cursor)
        cursor=next_cursor
    assert pages==expected, (label,len(pages),len(expected))
    print("COMPARE",label,len(pages),"ordered rows",len(seen),"cursors","OVERFLOW",overflow,flush=True)
    assert not overflow,(label,overflow)

try:
    failures=[]
    cases=(("json",19,6000),("json",None,1500),("gcx",19,6000),("gcx",None,900),
           ("compact",19,6000),("compact",None,900),("compact",None,180,"max_tokens"),
           ("gcx",None,180,"max_tokens"))
    for case in cases:
        try:
            compare(*case)
        except (AssertionError, KeyError, ValueError) as err:
            failures.append((case,str(err)[:400]))
    for fmt in ("json","gcx","compact","toon"):
        try:
            error,text=response(f"tiny/{fmt}",output(fmt,70))
            assert error, (fmt,text)
            match=re.search(r"max_bytes of at least (\d+)",text)
            assert match, (fmt,text)
            minimum=int(match[1])
            error,text=response(f"minimum/{fmt}",output(fmt,minimum))
            assert not error and len(text.encode())<=minimum and "/catalog/000" in text, (fmt,minimum,text)
            print("MINIMUM VERIFIED",fmt,minimum,flush=True)
        except (AssertionError, KeyError, ValueError) as err:
            failures.append((fmt,str(err)[:400]))
    for case,error in failures:
        print("CASE FAILURE",repr(case),error,flush=True)
    assert not failures, failures
    print("RESULT all live route pagination witnesses passed",flush=True)
finally:
    m.close()
    d.stop()
' >"$LINK_RUN/compare_routes.py"
python3 -I -u "$LINK_RUN/compare_routes.py"
