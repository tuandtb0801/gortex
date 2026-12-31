#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS="-O2 -g -fno-strict-aliasing" CGO_CXXFLAGS="-O2 -g -fno-strict-aliasing"
export LEGACY_RUN="$RUNNER_TEMP/doctor-legacy-fixture"
mkdir -p "$LEGACY_RUN/bin" "$LEGACY_RUN/download"
test "$(git rev-parse HEAD^)" = 59dac01f89f492b1c5be22ef3a1e0504fe8f1221
go build -trimpath -buildvcs=false -o "$LEGACY_RUN/bin/gortex-current" ./cmd/gortex/
asset=gortex_linux_amd64.tar.gz
prefix=https://github.com/zzet/gortex/releases/download/v0.64.10
(cd "$LEGACY_RUN/download" && curl -fsSL --retry 2 "$prefix/$asset" -o "$asset" && curl -fsSL --retry 2 "$prefix/checksums.txt" -o checksums.txt && grep -F "$asset" checksums.txt | sha256sum -c - && tar -xzf "$asset")
old=$(find "$LEGACY_RUN/download" -type f -name gortex -print)
test -x "$old"
cp "$old" "$LEGACY_RUN/bin/gortex-old"
printf '%s' 'from hashlib import sha256
import json
import os
from pathlib import Path
import statistics
import sqlite3
import subprocess as sp
import time
import urllib.request

root = Path(os.environ["LEGACY_RUN"])
store = root / "repo.sqlite"
repo = root / "project"
local_bin = root / "bin"
old = str(local_bin / "gortex-old")
current = str(local_bin / "gortex-current")
config = root / "config"
isolated_home = root / "fixture-home"
temp = root / "scratch"
for folder in (repo, config, isolated_home, temp):
    folder.mkdir()
drop = ("GORTEX_", "GIT_", "XDG_", "GITHUB_", "RUNNER_", "ACTIONS_")
env = {k:v for k,v in os.environ.items() if not k.startswith(drop)}
env.update(XDG_CONFIG_HOME=str(config), XDG_CACHE_HOME=str(root / "cache"),
           XDG_DATA_HOME=str(root / "data"), XDG_RUNTIME_DIR=str(temp), TMPDIR=str(temp),
           GORTEX_DAEMON_SOCKET=str(root / "g.sock"), GORTEX_DAEMON_PIDFILE=str(root / "g.pid"),
           GORTEX_DAEMON_LOGFILE=str(root / "g.log"), GORTEX_POTION_DOWNLOAD="0",
           GORTEX_DAEMON_HTTP_TOKEN="test-only", GIT_CONFIG_GLOBAL=str(root / "test.gitconfig"),
           PATH=str(local_bin) + os.pathsep + env["PATH"])

def run(args, cwd=repo, timeout=100, check=True):
    p = sp.run([str(x) for x in args], cwd=cwd, env=env, timeout=timeout, text=True, capture_output=True)
    if check and p.returncode:
        raise RuntimeError((str(args[0]), p.returncode, p.stdout[-3000:], p.stderr[-3000:]))
    return p

def commit(args):
    run(["git", "-c", "user.name=Validation", "-c", "user.email=validation@example.invalid", *args])

commit(["init", "-q", "-b", "main"])
(repo/"go.mod").write_text("module example.test/legacyfixture\n\ngo 1.22\n")
(repo/"example.go").write_text("package fixture\n\nfunc Ready() int { return 1 }\n")
commit(["add", "."])
commit(["commit", "-qm", "seed"])

def worktrees(stem, quantity):
    paths = []
    for i in range(1, quantity+1):
        name = f"{stem}-{i:02d}"
        path = root / name
        commit(["worktree", "add", "-qb", name, path])
        paths.append(path)
    return paths

class Daemon:
    def __init__(self, binary):
        self.binary = binary
        link = local_bin / "gortex"
        link.unlink(missing_ok=True)
        link.symlink_to(binary)
        self.log = (root / (Path(binary).name+".out")).open("w+")
        self.p = sp.Popen([binary,"daemon","start","--backend-path",str(store),
                          "--http-addr","127.0.0.1:29437"], cwd=root, env=env,
                          stdin=sp.DEVNULL, stdout=self.log, stderr=sp.STDOUT)
        limit = time.monotonic() + 180
        while self.p.poll() is None and time.monotonic() < limit:
            try:
                req = urllib.request.Request("http://127.0.0.1:29437/v1/health", headers={"Authorization":"Bearer test-only"})
                with urllib.request.urlopen(req,timeout=3) as response:
                    if response.status == 200:
                        return
            except OSError:
                time.sleep(0.3)
        self.stop()
        raise RuntimeError("fixture daemon did not become ready")

    def __enter__(self):
        return self

    def stop(self):
        if self.p.poll() is None:
            run([self.binary, "daemon", "stop"], timeout=35, check=False)
            try:
                self.p.wait(40)
            except sp.TimeoutExpired:
                self.p.terminate()
                self.p.wait(15)
        self.log.seek(0)
        print(self.log.read()[-2500:], flush=True)
        self.log.close()

    def __exit__(self, *exc):
        self.stop()

def raw_catalog(label):
    scans = [store, *sorted((root / "data").rglob("*.sqlite"))]
    for database in scans:
        if not database.is_file():
            continue
        with sqlite3.connect(database.resolve().as_uri() + "?mode=ro", uri=True, timeout=1) as db:
            if not db.execute("SELECT 1 FROM sqlite_schema WHERE name=?", ("checkouts",)).fetchone():
                continue
            rows = db.execute("SELECT root_path,effective_mode,admin_name,state FROM checkouts ORDER BY root_path").fetchall()
            print(label, database.name, json.dumps([(Path(p).name,m,a,s) for p,m,a,s in rows]), flush=True)

def fingerprint():
    names = list(config.rglob("config.yaml"))
    names.extend(p for p in (store,store.with_name(store.name+"-wal")) if p.exists())
    assert store in names and any(p.name=="config.yaml" for p in names), names
    return {p.name:sha256(p.read_bytes()).hexdigest() for p in names}

def doctor(args=()):
    r=run([current,"doctor","--json",*args],check=False)
    assert r.returncode in (0,1), (r.returncode,r.stdout[-600:],r.stderr[-600:])
    return json.loads(r.stdout), r.returncode

print("BEGIN four dedicated worktrees with released predecessor", flush=True)
dedicated = worktrees("legacy",4)
with Daemon(old):
    for wd in [repo, *dedicated]:
        flags = ["--as-worktree"] if wd != repo else []
        r=run([old,"track","--wait","--wait-timeout","120s",*flags,wd],cwd=wd,timeout=140)
        print("TRACK",wd.name,r.stderr[-550:], flush=True)
assert store.is_file()
raw_catalog("PREDECESSOR CATALOG")
print("PREDECESSOR CONFIG", [p.read_text()[-3800:] for p in config.rglob("config.yaml")], flush=True)
automatic = worktrees("auto",20)
print("MANIFEST",json.dumps({"dedicated":[p.name for p in dedicated],"automatic":[p.name for p in automatic]}),flush=True)
with Daemon(current):
    readiness=time.monotonic()+300
    while True:
        response=run([current,"repos","reconcile",repo],timeout=150,check=False)
        if response.returncode==0:
            break
        if response.returncode!=75 or "repo_loading" not in response.stderr or time.monotonic()>readiness:
            raise RuntimeError(("reconcile",response.returncode,response.stderr[-3000:]))
        time.sleep(2)
    until=time.monotonic()+300
    rows={}
    while time.monotonic()<until:
        status=run([current,"repos","families","--format","json","--index",repo])
        overview=json.loads(status.stdout)
        rows={c["root_path"]:c for f in overview["families"] for c in f.get("checkouts",[])}
        if {str(w) for w in automatic}.issubset(rows):
            break
        time.sleep(2)
    found={Path(path).name:c["effective_mode"] for path,c in rows.items()}
    print("CENSUS",json.dumps(found,sort_keys=True),flush=True)
    raw_catalog("UPGRADED CATALOG")
    proof,code=doctor()
    print("ADMIN DOCTOR",code,proof["legacy_state"],flush=True)
    assert all(found.get(p.name)=="automatic" for p in automatic),found
    before=fingerprint()
    elapsed=[]
    for _ in range(5):
        start=time.perf_counter()
        report, code=doctor()
        elapsed.append(time.perf_counter()-start)
        legacy=report["legacy_state"]
        print("DOCTOR",code,elapsed[-1],len(legacy.get("dedicated_corpora",[])),flush=True)
        assert legacy["checked"],legacy
        found={Path(item["root"]).name for item in legacy["dedicated_corpora"]}
        assert found=={p.name for p in dedicated}, found
    assert before==fingerprint(), "config/store digest changed during doctor readings"
    hidden, code=doctor(("--redact",))
    assert str(root) not in json.dumps(hidden["legacy_state"]), hidden["legacy_state"]
    print("ABSOLUTE_MEDIAN_SECONDS",statistics.median(elapsed),flush=True)
report, code=doctor()
assert report["legacy_state"]["checked"] is False, report["legacy_state"]
print("RESULT dedicated 4/4 automatic false positives 0/20; stock doctor digests and offline output verified",flush=True)
' >"$LEGACY_RUN/verify.py"
python3 -I "$LEGACY_RUN/verify.py"
