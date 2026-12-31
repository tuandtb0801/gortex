#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
export LINK_RUN="$RUNNER_TEMP/enrichment-save-replay"
mkdir -p "$LINK_RUN/bin"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
fold=00624d57010373a33d1344f52e31f1ed65ffdeb8
yield=9553676c2ba201c12da55f819d2bcd0d5df5ed0b
git fetch -q origin +refs/pull/2913/head:refs/remotes/pr/2913 +refs/pull/3387/head:refs/remotes/pr/3387
test "$(git rev-parse refs/remotes/pr/2913)" = "$fold"
test "$(git rev-parse refs/remotes/pr/3387)" = "$yield"
for side in base trial; do git worktree add -q --detach "$LINK_RUN/$side" "$base"; done
for head in "$fold" "$yield"; do
  git -C "$LINK_RUN/trial" -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$head"
done
test "$(git -C "$LINK_RUN/trial" rev-parse HEAD^{tree})" = ddbc5e04c93ba55fd250b0c61e0adb6f720dea1a
for side in base trial; do
  (cd "$LINK_RUN/$side" && go build -trimpath -buildvcs=false -o "$LINK_RUN/bin/$side" ./cmd/gortex/)
done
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
printf '%s' '"""saves.py seed <binary> <port> | <label> <binary> <port> <on|off> [dry]
#3387 (a type check that follows a save gives way to the next save of its worktree), #2913 (what it still owes survives a fold) and #2881, together, against main.
One linked worktree per agent, cells with 1, 4 and 8 agents. An agent edits a file (a new function that calls zzTarget<k>), looks for it with search_symbols, asks
get_callers with require_fresh, waits 3 s. on|off = GORTEX_ENRICHMENT_FOLLOWUP (off is the default). Then one agent writes like an editor (temporary file + rename).
  ack    time of the edit;  seen  until search_symbols has the name;  fresh  until get_callers(require_fresh) answers;  paid  after the last save until no type check is owed
RULES (written before the data), medians over both turns, order main, pr, pr, main:
  ack, seen, fresh: median at most 1.10 x main, or less than 10 ms more; 95 of 100: at most 1.20 x, or less than 25 ms more
  paid: at most 1.25 x main, or less than 2 s more;  processor time and written data of a cell: at most 1.10 x main
  no answer that says fresh and lacks the caller beyond main'"'"'s, refused answers not more than on main plus 2 in 100, not more names or callers missing at the end than on main;  with "on" ack or fresh should be shorter somewhere"""
import ctypes, io, json, os, pathlib, queue, shutil, sqlite3, subprocess, sys, tarfile, threading, time
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import portable_links as L

label, binary, port, toggle, size = sys.argv[1:]
port = int(port)
ON = toggle == "on"
P = pathlib.Path
B = P(os.environ["LINK_RUN"])
G = os.environ["GITHUB_WORKSPACE"]
FIXTURE = "1e5e528b762814af61103ad3de9154197fc3c8b0"
FILES = ['"'"'internal/graph/arg_positions.go'"'"', '"'"'internal/resolver/resolver.go'"'"', '"'"'internal/indexer/indexer.go'"'"', '"'"'internal/resolver/cross_repo.go'"'"']; N = 3 if size in ("pilot", "dry") else 20; AGENTS = 8
say = lambda *a: print(time.strftime('"'"'%H:%M:%S'"'"'), label, *a, flush=True)
def tree(name, rev):
    t = B / name
    if not t.exists():
        part = P(str(t) + '"'"'.part'"'"')
        data = subprocess.run(['"'"'git'"'"', '"'"'-C'"'"', G, '"'"'archive'"'"', rev, '"'"'go.mod'"'"', '"'"'go.sum'"'"', '"'"'internal'"'"', '"'"'cmd'"'"'], capture_output=True, check=True).stdout
        tarfile.open(fileobj=io.BytesIO(data)).extractall(part, filter='"'"'data'"'"')
        for p in part.rglob('"'"'*_test.go'"'"'): p.unlink()
        for p in part.rglob('"'"'testdata'"'"'): shutil.rmtree(p, ignore_errors=True)
        os.rename(part, t)
    return t
def written(pid):
    b = (ctypes.c_uint64 * 64)(); r = ctypes.CDLL('"'"'/usr/lib/libproc.dylib'"'"').proc_pid_rusage(pid, 2, ctypes.byref(b)); assert r == 0; return b[2 + 17]
def footprint(pid):
    b = (ctypes.c_uint64 * 64)(); return b[2 + 7] if ctypes.CDLL('"'"'/usr/lib/libproc.dylib'"'"').proc_pid_rusage(pid, 2, ctypes.byref(b)) == 0 else 0
class Peak:
    top = whole = 0
    def watch(s, pid):
        while True: n = footprint(pid); s.top, s.whole = max(s.top, n), max(s.whole, n); time.sleep(.2)
    def take(s): n, s.top = s.top, 0; return f'"'"'{n / 1e6:.0f} MB'"'"'
class Session:
    def __init__(s, d, cwd):
        s.n, s.q, s.cwd = 0, queue.Queue(), str(cwd)
        s.p = subprocess.Popen([d.binary, '"'"'mcp'"'"'], cwd=cwd, env=d.env | {'"'"'GORTEX_TOOLS'"'"': '"'"'full'"'"'}, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(d.root / '"'"'mcp.err'"'"', '"'"'a'"'"'), text=True, bufsize=1)
        threading.Thread(target=lambda: [s.q.put(json.loads(t)) for t in s.p.stdout if t.startswith('"'"'{'"'"')], daemon=True).start()
        s.rpc('"'"'initialize'"'"', {'"'"'protocolVersion'"'"': '"'"'2025-06-18'"'"', '"'"'capabilities'"'"': {}, '"'"'clientInfo'"'"': {'"'"'name'"'"': '"'"'check'"'"', '"'"'version'"'"': '"'"'1'"'"'}}); s.send({'"'"'jsonrpc'"'"': '"'"'2.0'"'"', '"'"'method'"'"': '"'"'notifications/initialized'"'"'})
    def send(s, m): s.p.stdin.write(json.dumps(m) + '"'"'\n'"'"'); s.p.stdin.flush()
    def rpc(s, method, params, limit=120):
        s.n += 1; s.send({'"'"'jsonrpc'"'"': '"'"'2.0'"'"', '"'"'id'"'"': s.n, '"'"'method'"'"': method, '"'"'params'"'"': params}); end = time.time() + limit
        while time.time() < end:
            try: m = s.q.get(timeout=1)
            except queue.Empty: continue
            if m.get('"'"'id'"'"') == s.n and '"'"'method'"'"' not in m: return m
        return {}
    def tool(s, name, a): return s.rpc('"'"'tools/call'"'"', {'"'"'name'"'"': name, '"'"'arguments'"'"': a, '"'"'_meta'"'"': {'"'"'cwd'"'"': s.cwd}})
t0 = tree("fixture", FIXTURE); root, seed = B / "current", B / "seed"
if root.exists(): sys.exit(f'"'"'{root} exists'"'"')
def reopen():
    d = L.Daemon.__new__(L.Daemon); d.root, d.binary, d.port, d.store, d.repo = root, binary, port, root / '"'"'store.sqlite'"'"', root / '"'"'repo'"'"'
    drop = ('"'"'GORTEX_'"'"', '"'"'GIT_'"'"', '"'"'XDG_'"'"', '"'"'GITHUB_'"'"', '"'"'RUNNER_'"'"', '"'"'ACTIONS_'"'"'); config_root = str(root / '"'"'home'"'"')
    d.env = {k: v for k, v in os.environ.items() if not k.startswith(drop)}
    for name in ('"'"'GOCACHE'"'"', '"'"'GOMODCACHE'"'"', '"'"'GOPATH'"'"'): d.env[name] = subprocess.run(['"'"'go'"'"', '"'"'env'"'"', name], capture_output=True, text=True, check=True).stdout.strip()
    d.env.update({k: config_root for k in ('"'"'XDG_CONFIG_HOME'"'"', '"'"'XDG_CACHE_HOME'"'"', '"'"'XDG_DATA_HOME'"'"', '"'"'XDG_RUNTIME_DIR'"'"')})
    d.env.update(TMPDIR=str(root / '"'"'tmp'"'"'), GORTEX_DAEMON_SOCKET=str(root / '"'"'d.sock'"'"'), GORTEX_DAEMON_PIDFILE=str(root / '"'"'d.pid'"'"'), GORTEX_DAEMON_LOGFILE=str(root / '"'"'daemon.log'"'"'), GORTEX_POTION_DOWNLOAD='"'"'0'"'"', GORTEX_DAEMON_HTTP_TOKEN='"'"'trial-only'"'"')
    for f in ('"'"'d.sock'"'"', '"'"'d.pid'"'"', '"'"'daemon.log'"'"', '"'"'stdout.txt'"'"', '"'"'mcp.err'"'"'): (root / f).unlink(missing_ok=True)
    d.env.update({'"'"'GORTEX_ENRICHMENT_FOLLOWUP'"'"': '"'"'on'"'"'} if ON else {}); d.log = open(root / '"'"'stdout.txt'"'"', '"'"'w'"'"')
    d.p = subprocess.Popen([binary, '"'"'daemon'"'"', '"'"'start'"'"', '"'"'--backend-path'"'"', str(d.store), '"'"'--http-addr'"'"', f'"'"'127.0.0.1:{port}'"'"'], cwd=root, env=d.env, stdin=subprocess.DEVNULL, stdout=d.log, stderr=subprocess.STDOUT)
    d.wait(lambda: L.urllib.request.urlopen(L.urllib.request.Request(f'"'"'http://127.0.0.1:{port}/v1/health'"'"', headers={'"'"'Authorization'"'"': '"'"'Bearer trial-only'"'"'}), timeout=5).status == 200, '"'"'the daemon did not answer'"'"')
    d.settle(15); return d
if label == '"'"'seed'"'"':
    src = root.parent / '"'"'src'"'"'; shutil.rmtree(src, ignore_errors=True); subprocess.run(['"'"'cp'"'"', '"'"'-cRp'"'"', str(t0), str(src)], check=True)
    for f in FILES: (src / f).write_text((src / f).read_text() + f'"'"'\nfunc zzTarget{FILES.index(f)}() int {{ return 0 }}\n\n// zz-mark\n'"'"')
    d = L.Daemon(root, binary, port, [('"'"'one'"'"', src)])
else:
    subprocess.run(['"'"'cp'"'"', '"'"'-cRp'"'"', str(seed), str(root)], check=True); d = reopen()
say('"'"'at rest'"'"')
def g(cwd, *a):
    r = subprocess.run(['"'"'git'"'"', '"'"'-c'"'"', '"'"'user.name=t'"'"', '"'"'-c'"'"', '"'"'user.email=t@example.invalid'"'"', '"'"'-c'"'"', '"'"'gc.auto=0'"'"', '"'"'-c'"'"', '"'"'maintenance.auto=false'"'"', *a], cwd=cwd, env=d.env, capture_output=True, text=True)
    if r.returncode: sys.exit(f'"'"'git {a}: {r.stdout[-300:]} {r.stderr[-300:]}'"'"')
    return r.stdout.strip()
def ask(q, *a):
    c = sqlite3.connect(f'"'"'{d.store.resolve().as_uri()}?mode=ro'"'"', uri=True, timeout=60)
    try: return c.execute(q, a).fetchall()
    finally: c.close()
def top(folder):
    r = ask('"'"'SELECT r.commit_generation_id, r.state, c.checkout_id, r.dirty_generation_id FROM checkout_routes r JOIN checkouts c USING(checkout_id) WHERE c.root_path=?'"'"', str(folder.resolve()))
    if not r or not r[0][0]: return (None, '"'"''"'"', '"'"''"'"')
    o = ask('"'"'SELECT tree_oid FROM view_generations WHERE generation_id=?'"'"', r[0][0]); return (r[0][2], r[0][1] if r[0][3] else '"'"'no files'"'"', o[0][0] if o else '"'"''"'"')
trees = [root / f'"'"'work{i}'"'"' for i in range(AGENTS)]; work = trees[0]
if label == '"'"'seed'"'"': [g(d.repo, '"'"'worktree'"'"', '"'"'add'"'"', '"'"'-q'"'"', '"'"'-b'"'"', f'"'"'work{i}'"'"', str(t)) for i, t in enumerate(trees)]
agents = [Session(d, t) for t in trees]; s = agents[0]
for a in ([s] if label == "seed" else agents): a.tool('"'"'search_symbols'"'"', {'"'"'query'"'"': '"'"'New'"'"', '"'"'limit'"'"': 5})
def freshness(result):
    data = {}
    if result.get("content"):
        try:
            data = json.loads(result["content"][0].get("text", "{}"))
        except (json.JSONDecodeError, TypeError):
            data = {}
        if not isinstance(data, dict):
            data = {}
    meta = result.get("_meta", {}).get("freshness", {})
    return {**data.get("freshness", {}), **meta}, data

def qualified(receipt, checkout):
    return bool(checkout) and receipt.get("checkout_id") == checkout and receipt.get("exact") is True and receipt.get("fresh") is True

def based():
    tree_id = g(d.repo, "rev-parse", "HEAD^{tree}")
    start = last = time.monotonic()
    note_path = work / "zz_note.md"
    args = {"id": f"repo/{FILES[0]}::zzTarget0", "format": "json", "depth": 1,
            "view": {"kind": "worktree", "path": str(work)}, "require_exact": True}
    note_path.write_text("# checkout validation\n")
    s.tool("get_callers", args)
    while True:
        routes = ask("SELECT r.state, r.commit_generation_id, r.dirty_generation_id "
                     "FROM checkout_routes r JOIN checkouts c USING(checkout_id) WHERE c.root_path=?",
                     str(work.resolve()))
        bases = ask("SELECT generation_kind, state, count(*) FROM view_generations "
                    "WHERE tree_oid=? GROUP BY generation_kind, state", tree_id)
        now = time.monotonic()
        if now - last >= 30:
            say("IDLE SEED", round(now-start,1), routes, bases)
            last = now
        dedicated = any(kind == "dedicated" and state == "ready" for kind,state,_ in bases)
        if dedicated and routes:
            strict = {**args, "require_fresh": True, "freshness_scope": "relations",
                      "wait_deadline": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time()+8))}
            reply = s.tool("get_callers", strict)
            result = reply.get("result") or {}
            receipt, _ = freshness(result)
            expected = top(work)[0]
            attached = receipt.get("commit_generation_id")
            generation = ask("SELECT generation_kind, state, tree_oid FROM view_generations WHERE generation_id=?", attached) if attached else []
            say("SEED ROUTE RECEIPT", round(now-start,1), receipt, generation,
                str(result.get("content", []))[:350] if result.get("isError") else "")
            if not result.get("isError") and not reply.get("error") and qualified(receipt, expected) and any(state == "ready" and tree == tree_id for _, state, tree in generation):
                break
        if now-start > 1500:
            say("RESULT BAD no qualified idle base", routes, bases)
            d.log.flush()
            tail = d.root / "stdout.txt"
            keep = ("dedicated", "publication", "superseded", "retirement", "settle", "debt")
            print("\n".join(line for line in tail.read_text(errors="replace").splitlines() if any(k in line for k in keep))[-12000:], flush=True)
            d.stop()
            sys.exit(1)
        time.sleep(5)
    note_path.unlink(missing_ok=True)
    d.settle(8)

if label == '"'"'seed'"'"':
    based(); say('"'"'base is there'"'"'); [a.tool('"'"'search_symbols'"'"', {'"'"'query'"'"': '"'"'New'"'"', '"'"'limit'"'"': 5}) for a in agents]; d.settle(8); [(a.p.kill(), a.p.wait()) for a in agents]; d.stop(); time.sleep(2); os.rename(root, seed); say('"'"'RESULT seed done'"'"'); sys.exit()
def text(r): return json.dumps(r.get('"'"'result'"'"', r))
d.settle(8); lock = threading.Lock(); count = [0]
def owed(folders):
    q = "SELECT count(*) FROM generation_producer_completeness WHERE producer='"'"'graph.semantic'"'"' AND state<>'"'"'complete'"'"' AND view_gen=?"
    n = 0
    for t in folders:
        x = ask('"'"'SELECT r.dirty_generation_id FROM checkout_routes r JOIN checkouts c USING(checkout_id) WHERE c.root_path=?'"'"', str(t.resolve()))
        if x and x[0][0]: n += ask(q, x[0][0])[0][0]
    return n
def one(s, folder, f, out, editor):
    with lock: count[0] += 1; name = f'"'"'zzOne{count[0]}x'"'"'
    k = FILES.index(f); new = f'"'"'func {name}() int {{ return zzTarget{k}() }}\n\n// zz-mark'"'"'; a = time.time()
    if editor:
        p = folder / f; q = p.with_name('"'"'.zz.tmp'"'"'); q.write_text(p.read_text().replace('"'"'// zz-mark'"'"', new)); os.replace(q, p)
    else: r = s.tool('"'"'edit_file'"'"', {'"'"'path'"'"': str(folder / f), '"'"'old_string'"'"': '"'"'// zz-mark'"'"', '"'"'new_string'"'"': new})
    b = time.time()
    if name not in (folder / f).read_text():
        out.append(("BAD", name if editor else text(r)[:400]))
        return
    while '"'"'::'"'"' + name not in text(s.tool('"'"'search_symbols'"'"', {'"'"'query'"'"': name, '"'"'limit'"'"': 3})) and time.time() - a < 120: time.sleep(.02)
    c = time.time()
    target = f"repo/{f}::zzTarget{k}"
    reply = s.tool("get_callers", {
        "id": target, "depth": 1, "limit": 500, "max_bytes": 0, "format": "json",
        "view": {"kind": "worktree", "path": str(folder)}, "require_exact": True,
        "require_fresh": True, "freshness_scope": "relations", "wait_deadline": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 60)),
    })
    e = time.time()
    result = reply.get("result") or {}
    fresh, data = freshness(result)
    checkout = top(folder)[0]
    matching_checkout = qualified(fresh, checkout)
    matched = any(x["to"] == target and x["from"] == f"repo/{f}::{name}" for x in data.get("edges", []))
    if not result or reply.get("error") or result.get("isError"):
        kind = "refused"
    elif fresh.get("fresh") is not True or not matching_checkout:
        kind = "not fresh"
    else:
        kind = "right" if matched else "WRONG"
    if kind in ("WRONG", "refused", "not fresh"):
        say("CALL STATE", kind, name, f, fresh, str(result.get("content", []))[:350])
    out.append((b - a, c - a, e - a, kind, (folder, f, name)))
def cell(where, n, editor=False):
    outs = [[] for _ in range(n)]; c0, w0 = L.cpu(d.p.pid)[0], written(d.p.pid)
    def run(i):
        time.sleep(i * .4)
        for k in range(N): one(agents[i], trees[i], FILES[k % 3], outs[i], editor); time.sleep(3.0)
    ts = [threading.Thread(target=run, args=(i,)) for i in range(n)]; [t.start() for t in ts]; [t.join() for t in ts]; end = time.time() - 3
    rows = [r for o in outs for r in o]; bad = [r for r in rows if r[0] == '"'"'BAD'"'"']; rows = [r for r in rows if r[0] != '"'"'BAD'"'"']
    if bad: say('"'"'RESULT BAD edits did not arrive'"'"', len(bad), bad[0]); d.stop(); os._exit(1)
    first = owed(trees[:n])
    while owed(trees[:n]) and time.time() - end < 180: time.sleep(.25)
    paid = time.time() - end; left = owed(trees[:n]); d.settle(3); c1, w1 = L.cpu(d.p.pid)[0], written(d.p.pid)
    lost = sum('"'"'::'"'"' + x[4][2] not in text(agents[trees.index(x[4][0])].tool('"'"'get_callers'"'"', {'"'"'id'"'"': f'"'"'repo/{x[4][1]}::zzTarget{FILES.index(x[4][1])}'"'"', '"'"'depth'"'"': 1, '"'"'limit'"'"': 500, '"'"'max_bytes'"'"': 0, '"'"'format'"'"': '"'"'json'"'"', '"'"'view'"'"': {'"'"'kind'"'"': '"'"'worktree'"'"', '"'"'path'"'"': str(x[4][0])}, '"'"'require_exact'"'"': True})) for x in rows)
    p = lambda j: (lambda v: f'"'"'{v[len(v) // 2] * 1000:.0f}/{v[min(len(v) - 1, int(len(v) * .95))] * 1000:.0f}/{v[-1] * 1000:.0f} ms'"'"')(sorted(r[j] for r in rows)); told = {}
    for r in rows: told[r[3]] = told.get(r[3], 0) + 1
    say(f'"'"'CELL {where}: ack {p(0)}, seen {p(1)}, fresh {p(2)}, {told}, owed at the end {first}, paid {paid:.1f} s (left {left}), callers missing {lost}, processor {c1 - c0:.1f} s, written {(w1 - w0) / 1e6:.0f} MB, highest memory {peak.take()}'"'"')
    print('"'"'DATA'"'"', json.dumps({'"'"'cell'"'"': where, '"'"'rows'"'"': [r[:4] for r in rows], '"'"'paid'"'"': paid, '"'"'left'"'"': left, '"'"'lost'"'"': lost, '"'"'cpu'"'"': c1 - c0, '"'"'written'"'"': w1 - w0}), flush=True)
for t in trees:
    for f in FILES:
        if '"'"'// zz-mark'"'"' not in (t / f).read_text(): sys.exit(f'"'"'RESULT BAD no mark in {f}'"'"')
peak = Peak(); threading.Thread(target=peak.watch, args=(d.p.pid,), daemon=True).start()
try:
    one(agents[0], trees[0], FILES[0], [], False); d.settle(5)  # the first save after a start prepares the worktree; it is no part of a cell
    for n in ((1,) if size == "pilot" else (1, 4, 8)): cell(f"{n} checkouts", n)
    cell("editor", 1, True)
finally: say('"'"'log lines about a panic:'"'"', sum('"'"'panic'"'"' in x for x in open(root / '"'"'daemon.log'"'"', errors='"'"'replace'"'"'))); d.stop()
[(x.p.kill(), x.p.wait()) for x in agents]; shutil.rmtree(root); say('"'"'RESULT done'"'"')
' >"$LINK_RUN/measure_enrichment_saves.py"

cd "$LINK_RUN"
case "$PART" in
  1) toggle=on ;;
  2) toggle=off ;;
  *) exit 2 ;;
esac
python3 -I -u measure_enrichment_saves.py seed "$LINK_RUN/bin/base" 29681 off dry
for side in base trial; do
  python3 -I -u measure_enrichment_saves.py "$toggle-pilot-$side" "$LINK_RUN/bin/$side" 29681 "$toggle" pilot | tee "$LINK_RUN/pilot-$side.log"
  python3 -c 'import json
from pathlib import Path
import sys
rows=[json.loads(line.split("DATA ",1)[1]) for line in Path(sys.argv[1]).read_text().splitlines() if line.startswith("DATA ")]
assert len(rows) == 2, rows
for row in rows:
    assert len(row["rows"]) == 3 and row["lost"] == 0 and all(r[3] == "right" for r in row["rows"]), row
print("RESULT strict selected checkout pilot verified")
' "$LINK_RUN/pilot-$side.log"
done
index=0
order=(base trial trial base)
if [[ "$toggle" == off ]]; then order=(trial base base trial); fi
for side in "${order[@]}"; do
  index=$((index+1))
  python3 -I -u measure_enrichment_saves.py "$toggle-$index-$side" "$LINK_RUN/bin/$side" 29681 "$toggle" full
done
