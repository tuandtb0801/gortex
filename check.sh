#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
export LINK_RUN="$RUNNER_TEMP/manifest-save-replay"
mkdir -p "$LINK_RUN/bin"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
pin=a98aeaccacd39cf753e0e3db7a4bcf41219ab7ac
git fetch -q origin +refs/pull/3577/head:refs/remotes/pr/3577
test "$(git rev-parse refs/remotes/pr/3577)" = "$pin"
for side in base trial; do git worktree add -q --detach "$LINK_RUN/$side" "$base"; done
git -C "$LINK_RUN/trial" -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$pin"
test "$(git -C "$LINK_RUN/trial" rev-parse HEAD^{tree})" = 7d313b0bdcd6827e3de366709358f2a50038fc47
for side in base trial; do
  (cd "$LINK_RUN/$side" && go build -trimpath -buildvcs=false -o "$LINK_RUN/bin/$side" ./cmd/gortex/)
done
for release in 15 16; do
  download="$LINK_RUN/release$release"
  asset=gortex_linux_amd64.tar.gz
  mkdir -p "$download"
  prefix="https://github.com/zzet/gortex/releases/download/v0.64.$release"
  curl -fsSL --retry 2 "$prefix/$asset" -o "$download/$asset"
  curl -fsSL --retry 2 "$prefix/checksums.txt" -o "$download/checksums.txt"
  (cd "$download" && grep -E "[ *]$asset\$" checksums.txt | sha256sum -c - && tar -xzf "$asset")
  binary=$(find "$download" -type f -name gortex -print)
  test -x "$binary"
  printf -v "LINK_RELEASE$release" '%s' "$binary"
  export "LINK_RELEASE$release"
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
printf '%s' 'import collections, json, os, pathlib, pickle, re, selectors, shutil, sqlite3, subprocess, sys, time, urllib.request
sys.path.insert(0, str(pathlib.Path(__file__).parent)); a = sys.argv[1:]
import portable_links as L
X = pathlib.Path(os.environ['"'"'LINK_RUN'"'"']); name, ext, port = a[0], tuple(a[2].split('"'"','"'"')), int(a[3]); progs = [p.split('"'"'='"'"',1) for p in a[4:]]
OLD = os.environ['"'"'LINK_RELEASE15'"'"']; src = pathlib.Path(a[1]); assert src.is_dir() and not (src / '"'"'.git'"'"').exists()
root = X / f'"'"'run-{name}'"'"'; assert not root.exists(); root.mkdir(); t0 = time.time()
say = lambda *x: print(time.strftime('"'"'%H:%M:%S'"'"'), name, *x, flush=True)
d = L.Daemon(root, OLD, port, [('"'"'one'"'"', src)])
def q(s):
    c = sqlite3.connect(f'"'"'{d.store.resolve().as_uri()}?mode=ro'"'"', uri=True, timeout=60)
    try: return c.execute(s).fetchall()
    finally: c.close()
def busy():  # processor seconds of the daemon so far
    t = subprocess.run(['"'"'ps'"'"', '"'"'-o'"'"', '"'"'cputime='"'"', '"'"'-p'"'"', str(d.p.pid)], capture_output=True, text=True).stdout.strip()
    return sum(float(x) * 60 ** i for i, x in enumerate(reversed(t.split('"'"':'"'"')))) if t else 0
def rest():
    t, good, last = time.time(), 0, busy()
    while good < 8:  # 12 s without owed work, with an index and with less than 0.15 s processor time per step
        assert time.time() - t < 900 and d.p.poll() is None, '"'"'work still owed or daemon gone'"'"'
        time.sleep(1.5); now = busy()
        try: owed = [r[0] for r in q('"'"'SELECT passes FROM repo_work_outstanding'"'"')]; n = q('"'"'SELECT count(*) FROM edges WHERE view_gen=0'"'"')[0][0]
        except sqlite3.Error: owed, n = ['"'"'?'"'"'], 0
        good = good + 1 if not owed and n and now - last < 0.15 else 0; last = now
    return set(q("SELECT f.text, t.text, e.kind, e.line, coalesce(e.origin,'"'"''"'"') FROM edges e JOIN symbol_ids f ON f.key=e.from_key JOIN symbol_ids t ON t.key=e.to_key WHERE e.view_gen=0"))
def start(binary):
    d.binary = binary; d.log = open(d.root / '"'"'stdout.txt'"'"', '"'"'a'"'"')
    d.p = subprocess.Popen([binary, '"'"'daemon'"'"', '"'"'start'"'"', '"'"'--backend-path'"'"', str(d.store), '"'"'--http-addr'"'"', f'"'"'127.0.0.1:{port}'"'"'], cwd=d.root, env=d.env, stdin=subprocess.DEVNULL, stdout=d.log, stderr=subprocess.STDOUT)
    d.wait(lambda: d.store.exists() and urllib.request.urlopen(urllib.request.Request(f'"'"'http://127.0.0.1:{port}/v1/health'"'"', headers={'"'"'Authorization'"'"': '"'"'Bearer trial-only'"'"'}), timeout=5).status == 200, '"'"'no answer'"'"')
    return rest()
def clear(): [p.unlink() for p in d.root.glob('"'"'store.sqlite*'"'"')]
mine = lambda s: {r for r in s if r[0].split('"'"'::'"'"')[0].lower().endswith(ext)}
sort = lambda t: '"'"'open'"'"' if '"'"'unresolved::'"'"' in t else '"'"'outside'"'"' if t.startswith(('"'"'external::'"'"', '"'"'ext::'"'"', '"'"'builtin::'"'"', '"'"'module::'"'"')) else '"'"'project'"'"'
count = lambda s: dict(sorted(collections.Counter(f'"'"'{r[2]}/{sort(r[1])}'"'"' for r in s).items()))
def differ(one, two, n=4):
    x, y = ({r[:4] for r in mine(out[k])} for k in (one, two)); say(f'"'"'{one} {len(x)} against {two} {len(y)}: missing'"'"', count(y - x), '"'"'extra'"'"', count(x - y))
    for what, s in (('"'"'missing'"'"', y - x), ('"'"'extra'"'"', x - y)):
        for r in sorted(r for r in s if r[2] in ('"'"'imports'"'"', '"'"'calls'"'"', '"'"'references'"'"'))[:n]: print('"'"'      '"'"', what, *r, flush=True)
out = {}
RANK = {'"'"'lsp_resolved'"'"': 6, '"'"'lsp_dispatch'"'"': 5, '"'"'ast_resolved'"'"': 4, '"'"'ast_inferred'"'"': 3, '"'"'text_matched'"'"': 2, '"'"'speculative'"'"': 1}
def lines(s):  # (from, kind, line) -> {target: rank}
    m = collections.defaultdict(dict)
    for f, t, k, l, o in mine(s):
        if sort(t) != '"'"'open'"'"' and k in ('"'"'calls'"'"', '"'"'tests'"'"', '"'"'arg_of'"'"'): m[f, k, l][t] = max(RANK.get(o, 0), m[f, k, l].get(t, 0))
    return m
def perline(what, base, pr, n=12):  # base, pr: names in out; fewer links or fewer confirmed links on a line = regression
    b, p = lines(out[base]), lines(out[pr]); lost, weaker, swapped, gained = [], [], [], []
    for key in b.keys() | p.keys():
        x, y = b.get(key, {}), p.get(key, {}); miss = [t for t in x if t not in y]
        if len(y) < len(x): lost.append((key, miss))
        elif sum(v >= 5 for v in y.values()) < sum(v >= 5 for v in x.values()): weaker.append((key, [(t, x[t], y.get(t)) for t in x if x[t] >= 5 and y.get(t, 0) < 5]))
        elif miss: swapped.append((key, miss, [t for t in y if t not in x]))
        if len(y) > len(x): gained.append((key, [t for t in y if t not in x]))
    say(f'"'"'PERLINE {what}: {base} -> {pr}: lines {len(b)} -> {len(p)}, fewer links {len(lost)}, fewer confirmed {len(weaker)}, swapped {len(swapped)}, more links {len(gained)}'"'"')
    for w, s in (('"'"'fewer'"'"', lost), ('"'"'weaker'"'"', weaker), ('"'"'swapped'"'"', swapped)):
        for r in sorted(s, key=str)[:n]: print('"'"'      '"'"', w, *r, flush=True)
    return {'"'"'lost'"'"': lost, '"'"'weaker'"'"': weaker, '"'"'swapped'"'"': swapped, '"'"'gained'"'"': gained}
def save_logger(binary, f, old, new):
    with (d.root / '"'"'mcp.log'"'"').open('"'"'a'"'"') as errors, subprocess.Popen(
        [binary, '"'"'mcp'"'"', '"'"'--proxy'"'"', '"'"'--tools'"'"', '"'"'full'"'"'], cwd=d.repo, env=d.env,
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors, text=True, bufsize=1,
    ) as client:
        seq = 0
        def request(method, params):
            nonlocal seq
            seq += 1
            notify = method.startswith('"'"'notifications/'"'"')
            message = dict(jsonrpc='"'"'2.0'"'"', method=method, params=params)
            if not notify:
                message['"'"'id'"'"'] = seq
            client.stdin.write(json.dumps(message)+'"'"'\n'"'"')
            client.stdin.flush()
            if notify:
                return None
            with selectors.DefaultSelector() as selector:
                selector.register(client.stdout, selectors.EVENT_READ)
                deadline = time.monotonic() + 180
                while time.monotonic() < deadline and selector.select(max(0, deadline-time.monotonic())):
                    line = client.stdout.readline()
                    if not line:
                        break
                    row = json.loads(line)
                    if row.get('"'"'id'"'"') == seq:
                        if '"'"'error'"'"' in row or row.get('"'"'result'"'"', {}).get('"'"'isError'"'"'):
                            raise RuntimeError(row)
                        return row.get('"'"'result'"'"')
            raise TimeoutError(method)
        request('"'"'initialize'"'"', {'"'"'protocolVersion'"'"':'"'"'2025-11-25'"'"','"'"'capabilities'"'"':{},'"'"'clientInfo'"'"':{'"'"'name'"'"':'"'"'link-verification'"'"','"'"'version'"'"':'"'"'1.0'"'"'}})
        request('"'"'notifications/initialized'"'"', {})
        start_time = time.monotonic()
        request('"'"'tools/call'"'"', {'"'"'name'"'"':'"'"'edit_file'"'"', '"'"'arguments'"'"': {'"'"'path'"'"':str(f), '"'"'old_string'"'"':old, '"'"'new_string'"'"':new}})
        ack = time.monotonic() - start_time
        assert new in f.read_text(encoding='"'"'utf-8'"'"'), f
        rows = rest()
        client.stdin.close()
        client.wait(timeout=15)
        return ack, rows


' >"$LINK_RUN/compare.py"
printf '%s' 'from pathlib import Path

root = Path(__file__).parent
template = (root / "compare.py").read_text()
init = template.split("twice = re.compile", 1)[0]
body = '"'"''"'"''"'"'
import json
import os

kind = os.environ.get("MANIFEST_KIND", "npm")
name_in_repo = "Cargo.toml" if kind == "cargo" else "package.json"
graph_path = "repo/" + name_in_repo
root_manifest = root / graph_path
original = root_manifest.read_bytes()
if kind == "cargo":
    import tomllib
    module = "fixedbitset"
    assert module not in tomllib.loads(original.decode())["workspace"]["dependencies"]
    header = b"[workspace.dependencies]\\n"
    assert original.count(header) == 1
    changed = original.replace(header, header + b'"'"'fixedbitset = "0.5"\\n'"'"')
    tomllib.loads(changed.decode())
else:
    manifest = json.loads(original)
    section = manifest.get("devDependencies", {})
    module = "@types/semver"
    assert module not in section
    section[module] = "^7.7.1"
    manifest["devDependencies"] = section
    changed = (json.dumps(manifest, indent=2) + "\\n").encode()

def edges(rows=None):
    return {
        row for row in (rest() if rows is None else rows)
        if row[0].split("::")[0] == graph_path
        or row[1].split("::")[0] == graph_path
        or module in row[1]
    }

def after_write():
    time.sleep(4)
    return edges()

def filled(stage, label):
    values = out[stage + "-" + label]
    return {row for row in values if row[2] not in ("defines", "contains")}

try:
    out["old"] = edges()
    d.stop()
    preserved = root / "preserved"
    preserved.mkdir()
    for path in d.root.glob("store.sqlite*"):
        shutil.copy2(path, preserved / path.name)
    clear()
    start(os.environ["LINK_RELEASE16"])
    d.stop()
    preserved16 = root / "preserved16"
    preserved16.mkdir()
    for path in root.glob("store.sqlite*"):
        shutil.copy2(path, preserved16 / path.name)
    for label, binary in progs:
        clear()
        for path in preserved.iterdir():
            shutil.copy2(path, d.root / path.name)
        out["upgrade-" + label] = edges(start(binary))
        d.stop()
        clear()
        for path in preserved16.iterdir():
            shutil.copy2(path, root / path.name)
        out["upgrade16-" + label] = edges(start(binary))
        d.stop()
        clear()
        out["fresh-" + label] = edges(start(binary))
        root_manifest.write_bytes(original + b"\\n")
        out["whitespace-" + label] = after_write()
        root_manifest.write_bytes(changed)
        out["dependency-added-" + label] = after_write()
        root_manifest.write_bytes(original)
        out["dependency-removed-" + label] = after_write()
        root_manifest.unlink()
        out["away-" + label] = after_write()
        root_manifest.write_bytes(original)
        out["restored-" + label] = after_write()
        d.stop()
        out["restart-" + label] = edges(start(binary))
        d.stop()
        clear()
        root_manifest.write_bytes(changed)
        out["fresh-with-dependency-" + label] = edges(start(binary))
        d.stop()
        root_manifest.write_bytes(original)
        for actual, expected in (
            ("upgrade", "fresh"), ("upgrade16", "fresh"), ("whitespace", "fresh"),
            ("dependency-added", "fresh-with-dependency"),
            ("dependency-removed", "fresh"), ("restored", "fresh"), ("restart", "fresh"),
        ):
            active, reference = filled(actual, label), filled(expected, label)
            missing, extra = reference - active, active - reference
            say(label, actual, len(active), "vs", expected, len(reference),
                "missing", len(missing), "extra", len(extra),
                "missing sample", sorted(missing)[:3], "extra sample", sorted(extra)[:3])
        say(label, "new dependency evidence",
            {step: sum(module in row[1] and row[0].split("::")[0] == graph_path
                       for row in out[step + "-" + label])
             for step in ("fresh", "dependency-added", "dependency-removed", "fresh-with-dependency")})
        say(label, "when manifest away", len(filled("away", label)))
finally:
    d.stop()
pickle.dump(out, open(X / f"{name}-focused.pkl", "wb"))
say("RESULT manifest parity completed")
shutil.rmtree(root)
'"'"''"'"''"'"'
exec(compile(init + body, "manifest-parity", "exec"))
' >"$LINK_RUN/manifest.py"
printf '%s' 'from pathlib import Path

here = Path(__file__).parent
setup = (here / "compare.py").read_text().split("twice = re.compile", 1)[0]
body = '"'"''"'"''"'"'
lock_rel = "repo/pnpm-lock.yaml"
lock_file = root / lock_rel
original = lock_file.read_bytes()
old_name, new_name = "abbrev@1.1.1", "abbrev@9000.0.0"
assert original.count(old_name.encode()) >= 2
assert new_name.encode() not in original
changed = original.replace(old_name.encode(),new_name.encode()).replace(b"abbrev: 1.1.1",b"abbrev: 9000.0.0")

def focus(rows=None):
    rows = rest() if rows is None else rows
    return {
        r for r in rows
        if r[0].split("::")[0] == lock_rel or r[1].split("::")[0] == lock_rel
        or old_name in r[0] or old_name in r[1] or new_name in r[0] or new_name in r[1]
    }

try:
    out["old"] = focus()
    d.stop()
    preserved = root / "kept"
    preserved.mkdir()
    for path in root.glob("store.sqlite*"):
        shutil.copy2(path, preserved/path.name)

    clear()
    start(os.environ["LINK_RELEASE16"])
    d.stop()
    preserved16 = root / "preserved16"
    preserved16.mkdir()
    for path in root.glob("store.sqlite*"):
        shutil.copy2(path, preserved16 / path.name)
    for label,binary in progs:
        def save(key, content):
            if content is None:
                lock_file.unlink()
            else:
                lock_file.write_bytes(content)
            time.sleep(4)
            out[key + "-" + label] = focus()

        clear()
        for path in preserved.iterdir():
            shutil.copy2(path, root/path.name)
        out["upgrade-" + label] = focus(start(binary))
        d.stop()
        clear()
        for path in preserved16.iterdir():
            shutil.copy2(path, root / path.name)
        out["upgrade16-" + label] = focus(start(binary))
        d.stop()
        clear()
        out["fresh-" + label] = focus(start(binary))
        save("whitespace", original + b"\\n")
        save("version", changed)
        save("revert", original)
        save("away", None)
        save("restored", original)
        d.stop()
        out["restart-" + label] = focus(start(binary))
        d.stop()
        clear()
        lock_file.write_bytes(changed)
        out["fresh-version-" + label] = focus(start(binary))
        d.stop()
        lock_file.write_bytes(original)

        for point, expected in (("upgrade","fresh"), ("upgrade16","fresh"), ("whitespace","fresh"), ("version","fresh-version"), ("revert","fresh"), ("restored","fresh"), ("restart","fresh")):
            actual_rows, expected_rows = out[point + "-" + label], out[expected + "-" + label]
            say(label, point, len(actual_rows), "vs", len(expected_rows), "missing", len(expected_rows - actual_rows), "extra", len(actual_rows - expected_rows))
        say(label, "versions in lockfile dependency edges", {
            point: [sum(r[0].split("::")[0] == lock_rel and version in r[1] for r in out[point+"-"+label]) for version in (old_name,new_name)]
            for point in ("fresh","version","fresh-version","revert","away","restored","restart")
        })
finally:
    d.stop()
pickle.dump(out, open(X / f"{name}-focused.pkl", "wb"))
say("RESULT pnpm lockfile parity completed")
shutil.rmtree(root)
'"'"''"'"''"'"'
exec(compile(setup+body, "lockfile-parity", "exec"))
' >"$LINK_RUN/lockfile.py"
case "$PART" in
  1) action=manifest ;;
  2) action=lockfile ;;
  *) exit 2 ;;
esac
repo=typeorm/typeorm
pin=49574856aae9455beb6ba9d3b412262f858d50d6
fixture typeorm "$repo" "$pin"
python3 -I "$LINK_RUN/$action.py" "typeorm-$action" "$LINK_RUN/typeorm" .ts 29621 base="$LINK_RUN/bin/base" trial="$LINK_RUN/bin/trial"
