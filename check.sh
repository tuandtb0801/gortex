#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
test "$RUNNER_ENVIRONMENT" = github-hosted
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
head=1151749f570596ed5842f5f15f3a682290cb165c
root="$RUNNER_TEMP/admission-pair-repeat"
mkdir -p "$root"
git fetch -q origin +refs/pull/2630/head:refs/remotes/pr/2630
test "$(git rev-parse refs/remotes/pr/2630)" = "$head"
git worktree add -q --detach "$root/base" "$base"
git worktree add -q --detach "$root/trial" "$base"
git -C "$root/trial" -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$head"
test "$(git -C "$root/trial" rev-parse HEAD^{tree})" = ab90e9737703c5593ab3c1fb1a8d130f772b2086

trial=$(git -C "$root/trial" rev-parse HEAD)
for side in base trial; do
  (cd "$root/$side" && go build -trimpath -o "$root/gortex-$side" ./cmd/gortex/)
done
(cd "$root/base" && go build -trimpath -o "$root/load" ./bench/load/)
test "$(findmnt -no FSTYPE /dev/shm)" = tmpfs
test "$(df -B1 --output=avail /dev/shm | tail -1)" -ge 1073741824
arena=$(mktemp -d /dev/shm/gortex-admission.XXXXXX)
hardware="$(nproc) logical CPUs, $(awk '/^MemTotal:/ {print $2}' /proc/meminfo) KiB RAM, hosted Linux"
printf '%s\n' 'import json, math, sys
from pathlib import Path
side, pair, state, agents, period, report = sys.argv[1:]
data = json.loads(Path(report).read_text())
assert len(data["cells"]) == 1
cell = data["cells"][0]
assert cell["files"] == 10 and cell["agents"] == int(agents) and cell["state"] == state and cell["topology"] == "independent"
assert not cell.get("error"), cell.get("error")
trials = cell["trials"]
assert len(trials) == int(agents), len(trials)
if cell["already_active_first_edit_samples"]:
    print("UNQUALIFIED", side, pair, agents, period, "already active", cell["already_active_first_edit_samples"])
    sys.exit(75)
assert all(r.get("first_send_to_confirmation_ms") is not None and r.get("confirmation_to_verified_publication_ms") is not None for r in trials), trials
def quantile(rows, key, q):
    values = sorted(r[key] for r in rows if r.get(key) is not None)
    if not values:
        return None
    return round(values[math.ceil(q*len(values))-1],3)
def stats(rows):
    complete = [{"elapsed": r["first_send_to_confirmation_ms"] + r["confirmation_to_verified_publication_ms"]}
                for r in rows if r.get("first_send_to_confirmation_ms") is not None
                and r.get("confirmation_to_verified_publication_ms") is not None]
    return {"count":len(rows),
            "graph_from_send_p95_ms":quantile(complete, "elapsed", .95),
            "verified_disk":sum(r.get("first_send_to_confirmation_ms") is not None for r in rows),
            "verified_graph":sum(r.get("confirmation_to_verified_publication_ms") is not None for r in rows),
            "disk_p50_ms":quantile(rows, "first_send_to_confirmation_ms", .5),
            "disk_p95_ms":quantile(rows, "first_send_to_confirmation_ms", .95),
            "graph_after_disk_p95_ms":quantile(rows, "confirmation_to_verified_publication_ms", .95),
            "ambiguous":sum(r.get("ambiguous_attempts",0) for r in rows),
            "resends":sum(r.get("resends",0) for r in rows)}
print("CELL", pair, side, state, agents, period, json.dumps(stats(trials),sort_keys=True))
print("ROUTE", pair, side, state, agents, period,
      "active_at_first_send", cell["already_active_first_edit_samples"],
      "route_waits", cell["mutation_route_waits"],
      json.dumps(cell.get("summary_by_starting_route",{}), sort_keys=True))
' > "$root/cell.py"
attempt_run() {
  local pair=$1 side=$2 state=$3 agents=$4 period=$5 attempt=$6 rev=$base
  local output="$arena/$pair-$side-$state-$agents-$period-$attempt"
  if [ "$side" = trial ]; then rev=$trial; fi
  mkdir "$output" || return 1
  if ! "$root/load" batch-admission --binary "$root/gortex-$side" --git-sha "$rev" \
      --harness-sha "$base" --scratch "$output" --hardware "$hardware" --affinity default \
      --filesystem tmpfs --agents "$agents" --files 10 --topology independent --state "$state" \
      --setup-timeout 4m --deadline 45s --call-timeout 12s --poll "$period" --edit-ack local >"$root/safe.log" 2>&1; then
    tail -25 "$root/safe.log"
    return 1
  fi
  local report
  report=$(find "$output" -name report.json -type f -print)
  test -n "$report" || return 1
  python3 -I "$root/cell.py" "$side" "$pair" "$state" "$agents" "$period" "$report"
}
run() {
  local attempt status
  for attempt in 1 2 3 4 5; do
    if attempt_run "$@" "$attempt"; then
      return 0
    else
      status=$?
      if [ "$status" != 75 ]; then return "$status"; fi
    fi
  done
  printf "COLD QUALIFICATION failed after five independent attempts\n" >&2
  return 75
}
case "$PART" in
  1) cadence=25ms; agents=8; pair_count=6 ;;
  2) cadence=75ms; agents=8; pair_count=6 ;;
  3) cadence=250ms; agents=8; pair_count=6 ;;
  4) cadence=25ms; agents=32; pair_count=3 ;;
  *) exit 2 ;;
esac
for poll in "$cadence"; do
  for pair in $(seq 1 "$pair_count"); do
    run "aa-${pair}-first" base first "$agents" "$poll"
    run "aa-${pair}-second" base first "$agents" "$poll"
    if (( pair % 2 )); then
      run "$pair" base first "$agents" "$poll"
      run "$pair" trial first "$agents" "$poll"
    else
      run "$pair" trial first "$agents" "$poll"
      run "$pair" base first "$agents" "$poll"
    fi
  done
done
printf '%s\n' 'RESULT same-harness cold worktree confirmation with repeated main control completed'
