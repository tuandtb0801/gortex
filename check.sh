#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS="-O2 -g -fno-strict-aliasing" CGO_CXXFLAGS="-O2 -g -fno-strict-aliasing"
U=/c/trigram-review
mkdir -p "$U/bin/base" "$U/bin/pr" "$U/src" "$U/t"
export UPW=$(cygpath -m "$U")
export KEEP_DIR=$(cygpath -m "$U/keep")
mkdir -p "$KEEP_DIR"
git config --global core.autocrlf false
git config --global core.longpaths true
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
head=caa413c6cd976aa074f90762f45fccaa26bdcee1
git fetch -q origin +refs/pull/3566/head:refs/remotes/pr/3566
test "$(git rev-parse refs/remotes/pr/3566)" = "$head"
git worktree add -q --detach "$U/base" "$base"
git worktree add -q --detach "$U/pr" "$base"
git -C "$U/pr" -c user.name=Timing -c user.email=timing@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$head"
test "$(git -C "$U/pr" rev-parse HEAD^{tree})" = a31b0f365649e6e2386c38391c3f61b966c54e93
git clone -q --depth 1 --branch v1.82.0 https://github.com/grpc/grpc-go "$U/src/grpc"
test "$(git -C "$U/src/grpc" rev-parse HEAD)" = bd239854f0ab7f1ee63457d47f7c1d2675e1f736
printf '\nfunc gortexReviewTrigram() int {\n\treturn 1000\n}\n' >>"$U/src/grpc/clientconn.go"
git -C "$U/src/grpc" -c user.name=Timing -c user.email=timing@example.invalid add clientconn.go
git -C "$U/src/grpc" -c user.name=Timing -c user.email=timing@example.invalid -c commit.gpgsign=false commit -qm 'Add one benchmark function'
printf '%s' 'from pathlib import Path
import os

root=Path(os.environ["UPW"])
for side in ("base","pr"):
    path=root/side/"internal/indexer/grep.go"
    s=path.read_text(encoding="utf-8")
    start=s.index("func (idx *Indexer) prepareTrigramSearcher(")
    end=s.index("\n}\n",start)+2
    scope=s[start:end]
    a="\tidx.trigramMu.Lock()\n"
    add="""\tif trigger := os.Getenv("GORTEX_TIMING_TRIGRAM_TRIGGER"); allowBuild && trigger != "" {
\t\tif os.Remove(trigger) == nil {
\t\t\tidx.trigramSearcher = nil
\t\t}
\t}
"""
    assert scope.count(a)==1
    scope=scope.replace(a,a+add)
    build = '"'"'trigram.Build(root, idx.knownFilePaths())'"'"' if side == '"'"'base'"'"' else '"'"'trigram.BuildUnless(root, idx.knownFilePaths(), idx.extractionLifecycle.closing)'"'"'
    a="\t\t\tidx.trigramSearcher = "+build
    b="""\t\t\tmarker := os.Getenv("GORTEX_TIMING_TRIGRAM_ACTIVE")
\t\t\tif marker != "" {
\t\t\t\t_ = os.WriteFile(marker, []byte("active"), 0o600)
\t\t\t}
"""+a+"""
\t\t\tif marker != "" {
\t\t\t\t_ = os.Remove(marker)
\t\t\t}"""
    assert scope.count(a)==1
    scope=scope.replace(a,b)
    path.write_text(s[:start]+scope+s[end:], encoding="utf-8", newline="\n")
    print(f"instrumented {side}: {build}", flush=True)
' >"$U/t/instrument.py"
python "$U/t/instrument.py"
for side in base pr; do
  (
    cd "$U/$side"
    printf 'checking tracer format and building %s\n' "$side"
    format=$(gofmt -l internal/indexer/grep.go)
    if [[ -n "$format" ]]; then
      printf 'tracer format differs: %s\n' "$format"
      gofmt -d internal/indexer/grep.go
      exit 1
    fi
    go build -trimpath -buildvcs=false -o "$U/bin/$side/gortex.exe" ./cmd/gortex/
  )
done
printf '%s' 'import ctypes, json, math, os, statistics, pathlib, queue, re, shutil, stat, subprocess, sys, threading, time
from ctypes import wintypes as W

P = pathlib.Path
U = P(os.environ['"'"'UPW'"'"'])
KEEP = P(os.environ['"'"'KEEP_DIR'"'"'])
BOX = U / '"'"'one'"'"'
PROFILE_DIR, REPOS, SNAP, TMP, EXE = BOX / '"'"'home'"'"', BOX / '"'"'repos'"'"', BOX / '"'"'snap'"'"', BOX / '"'"'tmp'"'"', BOX / '"'"'bin'"'"' / '"'"'gortex.exe'"'"'
PIDFILE = BOX / '"'"'daemon.pid'"'"'
SAVES = 20
MARKER, TRIGGER = TMP / '"'"'text-index-active'"'"', TMP / '"'"'fresh-text-index'"'"'
LEFT = shutil.ignore_patterns('"'"'*.sock'"'"', '"'"'*.pid'"'"')   # what a stopped daemon may leave behind and cannot be copied


class Fail(Exception):
    pass


def say(*a):
    print(time.strftime('"'"'%T'"'"'), *a, flush=True)


# ---- the Windows counters --------------------------------------------------------------------------------------------
# A job object holds the daemon and every program it starts afterwards (git), so processor time and bytes written count them too.

k32 = ctypes.WinDLL('"'"'kernel32'"'"', use_last_error=True)


class BasicAccounting(ctypes.Structure):
    _fields_ = [('"'"'TotalUserTime'"'"', W.LARGE_INTEGER), ('"'"'TotalKernelTime'"'"', W.LARGE_INTEGER), ('"'"'ThisPeriodUser'"'"', W.LARGE_INTEGER), ('"'"'ThisPeriodKernel'"'"', W.LARGE_INTEGER),
                ('"'"'PageFaults'"'"', W.DWORD), ('"'"'TotalProcesses'"'"', W.DWORD), ('"'"'ActiveProcesses'"'"', W.DWORD), ('"'"'Terminated'"'"', W.DWORD)]


class IoCounters(ctypes.Structure):
    _fields_ = [(n, ctypes.c_ulonglong) for n in ('"'"'ReadOps'"'"', '"'"'WriteOps'"'"', '"'"'OtherOps'"'"', '"'"'ReadBytes'"'"', '"'"'WriteBytes'"'"', '"'"'OtherBytes'"'"')]


class Accounting(ctypes.Structure):
    _fields_ = [('"'"'basic'"'"', BasicAccounting), ('"'"'io'"'"', IoCounters)]


class Memory(ctypes.Structure):
    _fields_ = [('"'"'cb'"'"', W.DWORD), ('"'"'PageFaultCount'"'"', W.DWORD)] + [(n, ctypes.c_size_t) for n in (
        '"'"'PeakWorkingSetSize'"'"', '"'"'WorkingSetSize'"'"', '"'"'QuotaPeakPagedPoolUsage'"'"', '"'"'QuotaPagedPoolUsage'"'"', '"'"'QuotaPeakNonPagedPoolUsage'"'"', '"'"'QuotaNonPagedPoolUsage'"'"',
        '"'"'PagefileUsage'"'"', '"'"'PeakPagefileUsage'"'"', '"'"'PrivateUsage'"'"')]


k32.OpenProcess.restype = W.HANDLE
k32.OpenProcess.argtypes = [W.DWORD, W.BOOL, W.DWORD]
k32.CreateJobObjectW.restype = W.HANDLE
k32.CreateJobObjectW.argtypes = [ctypes.c_void_p, W.LPCWSTR]
k32.AssignProcessToJobObject.argtypes = [W.HANDLE, W.HANDLE]
k32.QueryInformationJobObject.argtypes = [W.HANDLE, ctypes.c_int, ctypes.c_void_p, W.DWORD, ctypes.c_void_p]
k32.TerminateJobObject.argtypes = [W.HANDLE, W.UINT]
k32.K32GetProcessMemoryInfo.argtypes = [W.HANDLE, ctypes.c_void_p, W.DWORD]
k32.WaitForSingleObject.argtypes = [W.HANDLE, W.DWORD]
k32.WaitForSingleObject.restype = W.DWORD
k32.CloseHandle.argtypes = [W.HANDLE]


# ---- the daemon ------------------------------------------------------------------------------------------------------



def env(**more):
    e = {k: v for k, v in os.environ.items() if not k.upper().startswith(('"'"'XDG_'"'"', '"'"'GORTEX_'"'"', '"'"'GITHUB_'"'"', '"'"'RUNNER_'"'"', '"'"'ACTIONS_'"'"'))}
    e.update({'"'"'USERPROFILE'"'"': str(PROFILE_DIR), '"'"'APPDATA'"'"': str(PROFILE_DIR / '"'"'AppData'"'"' / '"'"'Roaming'"'"'), '"'"'LOCALAPPDATA'"'"': str(PROFILE_DIR / '"'"'AppData'"'"' / '"'"'Local'"'"'),
              '"'"'TEMP'"'"': str(TMP), '"'"'TMP'"'"': str(TMP), '"'"'PATH'"'"': str(EXE.parent) + os.pathsep + os.environ["PATH"], '"'"'GORTEX_DAEMON_PIDFILE'"'"': str(PIDFILE), '"'"'GOTOOLCHAIN'"'"': '"'"'local'"'"',
              '"'"'GORTEX_TIMING_TRIGRAM_ACTIVE'"'"': str(MARKER), '"'"'GORTEX_TIMING_TRIGRAM_TRIGGER'"'"': str(TRIGGER)})
    e.update(more)
    return e


def run(argv, timeout=120, cwd=None, extra=None):
    """(exit code, output); files, not pipes: a daemon that a command leaves behind must not keep this waiting"""
    n = TMP / f'"'"'o{time.monotonic_ns()}'"'"'
    with open(n, '"'"'wb'"'"') as o:
        p = subprocess.Popen(argv, cwd=cwd or REPOS, env=env(**(extra or {})), stdin=subprocess.DEVNULL, stdout=o, stderr=subprocess.STDOUT)
        try:
            rc = p.wait(timeout)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
            rc = -9
    return rc, n.read_text(encoding='"'"'utf-8'"'"', errors='"'"'replace'"'"')


def gortex(*a, **k):
    return run([str(EXE), *a], **k)


def git(repo, *a):
    r = subprocess.run(['"'"'git'"'"', '"'"'-c'"'"', '"'"'user.name=t'"'"', '"'"'-c'"'"', '"'"'user.email=t@example.invalid'"'"', '"'"'-c'"'"', '"'"'gc.auto=0'"'"', *a], cwd=repo, env=env(), capture_output=True,
                       encoding='"'"'utf-8'"'"', errors='"'"'replace'"'"')
    if r.returncode:
        raise Fail(f'"'"'git {" ".join(a)}: {r.stderr.strip()[:300]}'"'"')
    return r.stdout.strip()


class Daemon:
    def __init__(self, tag):
        self.tag, self.t0 = tag, time.time()
        PIDFILE.unlink(missing_ok=True)
        rc, out = gortex("daemon", "start", "--detach", timeout=900, extra={"GODEBUG":"gctrace=1"})
        if rc:
            raise Fail(f'"'"'{tag}: the daemon did not start: {out[-800:]}'"'"')
        end = time.time() + 30
        while not PIDFILE.exists() and time.time() < end:
            time.sleep(.05)
        self.pid = int(PIDFILE.read_text().split()[0])
        # query, set quota, terminate, read memory, wait
        self.h = k32.OpenProcess(0x0400 | 0x0100 | 0x0001 | 0x0010 | 0x100000, False, self.pid)
        self.job = k32.CreateJobObjectW(None, None)
        if not self.h or not self.job or not k32.AssignProcessToJobObject(self.job, self.h):
            raise Fail(f'"'"'{tag}: the daemon could not be put into a job: error {ctypes.get_last_error()}'"'"')

    def alive(self):
        return k32.WaitForSingleObject(self.h, 0) == 0x102

    def accounting(self):
        a = Accounting()
        if not k32.QueryInformationJobObject(self.job, 8, ctypes.byref(a), ctypes.sizeof(a), None):
            raise Fail(f'"'"'{self.tag}: no job accounting: error {ctypes.get_last_error()}'"'"')
        return a

    def cpu(self):
        a = self.accounting()
        return (a.basic.TotalUserTime + a.basic.TotalKernelTime) / 1e7

    def memory(self):
        m = Memory()
        m.cb = ctypes.sizeof(m)
        if not k32.K32GetProcessMemoryInfo(self.h, ctypes.byref(m), m.cb):
            raise Fail(f'"'"'{self.tag}: no memory counters: error {ctypes.get_last_error()}'"'"')
        return m

    def stop(self, name):
        gortex('"'"'daemon'"'"', '"'"'stop'"'"', timeout=300)
        if k32.WaitForSingleObject(self.h, 320000) != 0:
            say(self.tag, '"'"'did not stop in time, stopped by force'"'"')
        k32.TerminateJobObject(self.job, 1)
        k32.WaitForSingleObject(self.h, 30000)
        k32.CloseHandle(self.h)
        k32.CloseHandle(self.job)
        out = KEEP / name
        out.mkdir(parents=True, exist_ok=True)
        for f in PROFILE_DIR.rglob('"'"'daemon*.log'"'"'):
            shutil.copyfile(f, out / f.name)
            f.unlink()


def status():
    rc, out = gortex('"'"'daemon'"'"', '"'"'status'"'"', '"'"'--format'"'"', '"'"'json'"'"', timeout=60)
    try:
        return json.loads(out[out.index('"'"'{'"'"'):])
    except ValueError:
        return {}


def quiet(d, limit, hold=15):
    """waits until the start work is done and less than a quarter of one processor is used"""
    start, okay, used, wall, s, busy = time.time(), None, d.cpu(), time.time(), {}, 0
    while time.time() - start < limit:
        time.sleep(2.5)
        if not d.alive():
            raise Fail(f'"'"'{d.tag}: the daemon is gone'"'"')
        s, now, t = status(), d.cpu(), time.time()
        busy = (now - used) / (t - wall)
        used, wall = now, t
        if s.get('"'"'ready'"'"') and s.get('"'"'enrichment_complete'"'"') and busy < .25:
            okay = okay or t
            if t - okay >= hold:
                return round(okay - d.t0, 1)
        else:
            okay = None
    raise Fail(f'"'"'{d.tag}: not quiet after {limit} s: ready={s.get("ready")} start work done={s.get("enrichment_complete")} processors in use={busy:.2f}'"'"')


# ---- the client ------------------------------------------------------------------------------------------------------

class Mcp:
    def __init__(self, cwd):
        self.err = open(TMP / f'"'"'mcp-{time.monotonic_ns()}.err'"'"', '"'"'wb'"'"')
        self.p = subprocess.Popen([str(EXE), '"'"'mcp'"'"'], cwd=cwd, env=env(GORTEX_TOOLS='"'"'full'"'"'), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.err,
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


# ---- the measure -----------------------------------------------------------------------------------------------------

def writable(func, path, _):
    os.chmod(path, stat.S_IWRITE)
    func(path)


def remove(path):
    for _ in range(20):
        try:
            if path.exists():
                shutil.rmtree(path, onerror=writable)
            return
        except OSError:
            time.sleep(.5)
    shutil.rmtree(path, onerror=writable)



def require_ok(result, description):
    err, text = result
    if err:
        raise Fail(f"{description}: {text[:320]}")
    return text


def line(number):
    return f'"'"'func gortexReviewTrigram() int {{\n\treturn {number}\n}}'"'"'


def symbol_id(editor):
    match = re.compile(r'"'"'([\w./-]*clientconn\.go::gortexReviewTrigram)'"'"')
    deadline = time.monotonic() + 120
    last = ""
    while time.monotonic() < deadline:
        err, last = editor.tool("search_symbols", {"query": "gortexReviewTrigram", "limit": 5}, timeout=20)
        if not err and (found := match.search(last)):
            return found[1]
        time.sleep(1)
    raise Fail(f"fixture symbol was not indexed: {last[:420]}")


def read_source(editor, symbol, require_fresh_receipt=True):
    return editor.tool("get_symbol_source", {
        "id": symbol, "require_fresh": True,
    }, timeout=12, require_fresh_receipt=require_fresh_receipt)


def sample(d, repo, search, editor, symbol, number):
    memory_before=d.memory()
    initial=memory_before.WorkingSetSize
    TRIGGER.write_text("run", encoding="utf-8")
    measured = []
    error = []
    def lookup():
        try:
            require_ok(search.tool("search_text", {"query":"ClientConn","limit":20}), "text search")
        except Exception as e:
            error.append(str(e))

    thread = threading.Thread(target=lookup, daemon=True)
    thread.start()
    start = time.monotonic()
    while not MARKER.exists() and thread.is_alive() and time.monotonic() - start < 30:
        time.sleep(.001)
    if not MARKER.exists():
        thread.join(timeout=60)
        if error or thread.is_alive():
            raise Fail(f"search failed before entering the full build: {error}")
        print("unqualified: full build marker not observed", flush=True)
        return None
    first_memory=d.memory()
    measured.append(first_memory.WorkingSetSize)
    private_commit=[first_memory.PrivateUsage]
    def memory():
        while thread.is_alive():
            process_memory=d.memory()
            measured.append(process_memory.WorkingSetSize)
            private_commit.append(process_memory.PrivateUsage)
            time.sleep(.005)
    sampler = threading.Thread(target=memory)
    sampler.start()
    t = time.monotonic()
    counter_start = time.perf_counter_ns()
    require_ok(editor.tool("edit_file", {
        "path": str(repo / "clientconn.go"),
        "old_string": line(number),
        "new_string": line(number + 1),
    }), "edit")
    ack = (time.perf_counter_ns() - counter_start) / 1e9
    previous_ack = time.monotonic() - t
    active_at_ack = MARKER.exists()
    readback = None
    last = ""
    while time.monotonic() - t < 90:
        err, text = read_source(editor, symbol)
        if err:
            last = text
        if not err:
            if f"return {number+1}" not in text:
                raise Fail("a strict read returned without the saved body")
            readback = (time.perf_counter_ns() - counter_start) / 1e9
            previous_back = time.monotonic() - t
            break
        time.sleep(.02)
    thread.join(timeout=90)
    sampler.join(timeout=15)
    if thread.is_alive() or sampler.is_alive() or error or readback is None or not measured:
        raise Fail(f"incomplete observation: search_running={thread.is_alive()} "
                   f"sampler_running={sampler.is_alive()} search_errors={error} "
                   f"memory_samples={len(measured)} readback={readback} last_read={last[:420]}")
    return {"ack_ms":ack*1000, "back_ms":readback*1000,
            "previous_ack_ms":previous_ack*1000, "previous_back_ms":previous_back*1000,
            "rss_mib":max(measured)/2**20, "starting_mib":initial/2**20, "growth_mib":max(0,max(measured)-initial)/2**20, "private_start_mib":memory_before.PrivateUsage/2**20, "private_peak_mib":max(private_commit)/2**20, "build_active_at_ack":active_at_ack}


def prepare_arm(side, label, reference, anchor=None):
    repo = REPOS/"grpc"
    for attempt in range(1,11):
        remove(PROFILE_DIR)
        shutil.copytree(SNAP, PROFILE_DIR, ignore=LEFT)
        shutil.copy2(U/"bin"/side/"gortex.exe", EXE)
        git(repo, "restore", "--", "clientconn.go")
        for marker in (MARKER, TRIGGER):
            marker.unlink(missing_ok=True)
        started = f"{label}-start{attempt}"
        d = Daemon(started)
        try:
            quiet(d, 1200)
            ready = d.memory()
        except BaseException:
            d.stop(started)
            raise
        rss = ready.WorkingSetSize/2**20
        private = ready.PrivateUsage/2**20
        matches_reference = reference is None or close_start(rss, reference)
        matches_anchor = anchor is None or close_start(rss, anchor)
        matched = matches_reference and matches_anchor
        print("ARM READY",started,rss,private,"reference",reference,"anchor",anchor,"qualified",matched,flush=True)
        if matched:
            return d, repo, rss
        d.stop(started)
    raise Fail(f"{label}: no comparable pre-client working set in ten attempts")


def close_start(a, b):
    return max(a,b) <= min(a,b) * 1.025


def arm(side, label, reference=None, anchor=None):
    d, repo, ready_rss = prepare_arm(side,label,reference,anchor)
    rows=[]
    try:
        search, editor = Mcp(repo), Mcp(repo)
        try:
            symbol = symbol_id(editor)
            err, text = read_source(editor, symbol, require_fresh_receipt=False)
            if err or "return 1000" not in text:
                raise Fail(f"preflight strict source for {symbol}: {text[:420]}")
            for before, after in ((1000, 1001), (1001, 1000)):
                require_ok(editor.tool("edit_file", {
                    "path": str(repo / "clientconn.go"),
                    "old_string": line(before), "new_string": line(after),
                }), "untimed readback preflight edit")
                for _ in range(40):
                    err, text = read_source(editor, symbol)
                    if not err and f"return {after}" in text:
                        break
                    time.sleep(.1)
                else:
                    raise Fail(f"{side}: no fresh source receipt after untimed save: {text[:420]}")
            print(f"{side}: verified strict reads for {symbol}", flush=True)
            for _ in range(4):
                require_ok(search.tool("search_text", {"query":"ClientConn","limit":20}), "warming search")
            start_memory=d.memory()
            print("ARM MEASURE START",label,start_memory.WorkingSetSize/2**20,start_memory.PrivateUsage/2**20,flush=True)
            number = 1000
            first_gc=time.time()-d.t0
            for attempt in range(SAVES):
                row = sample(d, repo, search, editor, symbol, number)
                if row is not None:
                    number += 1
                    row.update(arm=side, label=label, sample=attempt, part=int(os.environ["PART"]))
                    rows.append(row)
                    print("sample " + json.dumps(row), flush=True)
            last_gc=time.time()-d.t0
            if number - 1000 < 16:
                raise Fail(f"{side}: only {number-1000} confirmed attempts")
        finally:
            search.close()
            editor.close()
    finally:
        d.stop(label)
    gc=[]
    for log in (KEEP/label).glob("daemon*.log"):
        for match in re.finditer(r"(?m)^gc \d+ @([0-9.]+)s .*?, (\d+)->(\d+)->(\d+) MB,",log.read_text(errors="replace")):
            if first_gc <= float(match[1]) <= last_gc:
                gc.append(int(match[3]))
    print("HEAP",label,"measured_collections",len(gc),"peak_MB",max(gc,default=None),flush=True)
    return rows, ready_rss

def p95(values):
    return sorted(values)[math.ceil(.95*len(values))-1]

def verdict(label, left, right, control):
    values={}
    for key in ("ack_ms","back_ms"):
        before,after=(p95([s[key] for s in rows]) for rows in (left,right))
        values[key]=[before,after,after<=max(before*1.10,before+10)]
    for key in ("previous_ack_ms","previous_back_ms"):
        values[key]=[p95([s[key] for s in rows]) for rows in (left,right)]
    for key in ("rss_mib","starting_mib","growth_mib","private_start_mib","private_peak_mib"):
        before,after=(max(s[key] for s in rows) for rows in (left,right))
        values[key]=[before,after]
    values["working_set_pass"]=values["rss_mib"][1] <= values["rss_mib"][0]*1.05
    values["qualified_build_ack"]=sum(row["build_active_at_ack"] for row in right)
    print("PAIRED",label,"CONTROL" if control else "CURRENT",json.dumps(values,sort_keys=True),flush=True)
    return all(values[k][2] for k in ("ack_ms","back_ms")) and values["working_set_pass"] and values["qualified_build_ack"]>0


def clock_preflight():
    low, high = (time.get_clock_info(n) for n in ("monotonic","perf_counter"))
    ticks = [time.perf_counter_ns() for _ in range(20000)]
    positive = [b-a for a,b in zip(ticks,ticks[1:]) if b>a]
    print("CLOCKS",sys.version,low,high,"observed minimum ns",min(positive,default=None),flush=True)
    if high.resolution > .0001 or not positive or min(positive) > 100000:
        raise Fail("the benchmark counter cannot resolve a tenth of a millisecond")


clock_preflight()
for p in (PROFILE_DIR / ".gortex", REPOS, TMP, EXE.parent):
    p.mkdir(parents=True, exist_ok=True)
shutil.copytree(U / "src" / "grpc", REPOS / "grpc")
repo = (REPOS / "grpc").as_posix()
(PROFILE_DIR / ".gortex" / "config.yaml").write_text(f"repos:\n  - path: {repo}\n    name: grpc\n", encoding="utf-8")
shutil.copy2(U / "bin" / "base" / "gortex.exe", EXE)
d = Daemon("seed")
try:
    quiet(d, 2400)
finally:
    d.stop("seed")
shutil.copytree(PROFILE_DIR, SNAP, ignore=LEFT)
first=int(os.environ["PART"])==1
warmup_side="base" if first else "pr"
print("PREDECLARED WARMUP",warmup_side,flush=True)
arm(warmup_side,"warmup")
orders=(("base","pr"),("pr","base")) if first else (("pr","base"),("base","pr"))
startups = {"base": [], "pr": []}
for calibration in range(1,7):
    for side in orders[(calibration - 1) % 2]:
        label = f"startup-only-{calibration}-{side}"
        daemon, _, rss = prepare_arm(side,label,None)
        try:
            startups[side].append(rss)
        finally:
            daemon.stop(label)
    overlap = sorted((base + trial) / 2 for base in startups["base"] for trial in startups["pr"] if close_start(base, trial))
    if calibration >= 4 and overlap:
        break
if not overlap:
    raise Fail(f"Independent startup calibration found no comparable region: {startups}")
# Choose the least and greatest observed shared startup states before sampling edits.
anchors = (overlap[0], overlap[-1])
base_sorted = sorted(startups["base"])
control_anchor = base_sorted[len(base_sorted) // 2]
print("PREDECLARED STARTUP-ONLY CALIBRATION",startups,"shared anchors",anchors,"control anchor",control_anchor,flush=True)
passed=True
for pair,order in enumerate(orders,1):
    if pair==2:
        before, ready = arm("base","control-0",anchor=control_anchor)
        after, _ = arm("base","control-1",ready)
        passed &= verdict("same-binary",before,after,True)
    left, right = order
    first_rows, ready = arm(left,f"pair-{pair}-{left}",anchor=anchors[pair-1])
    second_rows, _ = arm(right,f"pair-{pair}-{right}",ready)
    by_binary = {left:first_rows, right:second_rows}
    passed &= verdict(f"matched-{pair}",by_binary["base"],by_binary["pr"],False)
print("RESULT all saves verified during the actual indexed-text build",flush=True)
if not passed:
    raise SystemExit("At least one pair missed the preset working-set or latency gate")
' >"$U/t/bench.py"
python "$U/t/bench.py"
