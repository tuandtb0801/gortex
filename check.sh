#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS="-O2 -g -fno-strict-aliasing" CGO_CXXFLAGS="-O2 -g -fno-strict-aliasing"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
head=c3d7c7093e844dcbad89a077fc12cbfb24c217e0
git fetch -q origin +refs/pull/3601/head:refs/remotes/pr/3601
test "$(git rev-parse refs/remotes/pr/3601)" = "$head"
git merge-base --is-ancestor "$base" "$head"
test "$(git rev-parse "$head^{tree}")" = 8a8a37897450e55d6ce0efab60874019a23a91fb
if [ "$RUNNER_OS" = Windows ]; then root="$(cygpath -u "$RUNNER_TEMP")/relations"; else root="$RUNNER_TEMP/relations"; fi
git worktree add -q --detach "$root" "$head"
cd "$root"
git diff --check "$base" "$head"
mapfile -d "" -t changed < <(git diff --name-only --diff-filter=ACMRT -z "$base" "$head" -- "*.go")
test "${#changed[@]}" -gt 0
test -z "$(gofmt -l "${changed[@]}")"
race=(-trimpath -race -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
functions_for() {
  local package=$1
  git diff --function-context "$base" "$head" -- "internal/$package/*_test.go" | sed -nE "s/^[ +]func (Test[A-Za-z0-9_]+)\(.*/\1/p" | sort -u | paste -sd "|" -
}
shard() {
  local package=$1 selected=$2 tests
  tests=$(functions_for "$package")
  test -n "$tests"
  printf "Checking %s %s %s\n" "$package" "$selected" "$tests"
  go test "${race[@]}" -tags "gortex_${package}_sharded,gortex_${package}_$selected" "./internal/$package" -run "^($tests)$" -count=1 -timeout 45m -v
}
lint() {
  go vet "$@"
  go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
  "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners --concurrency=2 "$@"
}
if [ "$RUNNER_OS" = Windows ]; then
  case "$PART" in
    1|2) shard indexer "shard$PART"; shard mcp "shard$PART" ;;
    3) go test "${race[@]}" ./internal/graphview/... -count=1 -timeout 45m
       go vet ./internal/graphview/... ;;
    *) exit 2 ;;
  esac
else
  case "$PART" in
    1) go test "${race[@]}" ./cmd/gortex/... ./internal/graphview/... ./internal/daemon/... -count=1 -timeout 45m
       lint ./cmd/gortex/... ./internal/graphview/... ./internal/daemon/... ;;
    2) shard indexer shard1; lint ./internal/indexer/... ;;
    3) shard indexer shard2 ;;
    4) shard mcp shard1; lint ./internal/mcp/... ;;
    5) shard mcp shard2 ;;
    *) exit 2 ;;
  esac
fi
