#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
pin=adced69f87a0b52370da4c259f7b0c96e779cb5d
root="$RUNNER_TEMP/facade-catalog-controls"
mkdir -p "$root"
git fetch -q origin +refs/pull/3677/head:refs/remotes/pr/3677
test "$(git rev-parse refs/remotes/pr/3677)" = "$pin"
for side in base trial; do git worktree add -q --detach "$root/$side" "$base"; done
git -C "$root/trial" -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$pin"
test "$(git -C "$root/trial" rev-parse HEAD^{tree})" = 935abef1788936e4b427fcec9943b6d8e4e30b80
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
for side in base trial; do
  code=0
  (cd "$root/$side" && go test "${race[@]}" ./cmd/gortex/ -run '^TestDispatcher_LoadingLinkedCheckoutFacadeCatalog$' -count=1 -timeout 25m -v) > "$root/$side.log" 2>&1 || code=$?
  printf 'WINDOWS CATALOG PATH %s exit %s\n' "$side" "$code"
  grep -E '^--- (PASS|FAIL):|^[[:space:]]+--- (PASS|FAIL):|^FAIL|expected:|actual  :' "$root/$side.log"
  grep -Eq '^--- (PASS|FAIL): TestDispatcher_LoadingLinkedCheckoutFacadeCatalog ' "$root/$side.log"
done
