#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
pr=3642; head=3577bcd47cc2b33bead39a473da72c61e9848913
git fetch -q origin "+refs/pull/$pr/head:refs/remotes/pr/$pr"
test "$(git rev-parse "refs/remotes/pr/$pr")" = "$head"
git worktree add -q --detach "$RUNNER_TEMP/exact" "$head"
cd "$RUNNER_TEMP/exact"
base=$(git merge-base HEAD refs/remotes/origin/main)
git diff --check "$base" HEAD
mapfile -d '' -t gofiles < <(git diff --name-only --diff-filter=ACMRT -z "$base" HEAD -- '*.go')
test "${#gofiles[@]}" -gt 0
test -z "$(gofmt -l "${gofiles[@]}")"
printf 'PR %s exact %s part %s\n' "$pr" "$head" "$PART"
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
check_shards() {
  local pack=$1 pattern=$2 shard
  for shard in shard1 shard2; do
    go test "${race[@]}" -tags "gortex_${pack}_sharded,gortex_${pack}_$shard" "./internal/$pack/" -run "$pattern" -count=1 -timeout 45m -v
  done
}
lint() {
  go vet "$@"
  go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
  "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners "$@"
}
case "$PART" in
  1) go test "${race[@]}" ./internal/graph/ ./internal/parser/languages/ ./internal/resolver/ -count=1 -timeout 55m ;;
  2)
    check_shards indexer "TestFnValue|TestFunctionValuesKeepTheirTargetWhenSavesJoin|TestStaleLangsDetection|TestExtractorVersion"
    lint ./internal/graph/ ./internal/parser/languages/ ./internal/resolver/ ./internal/indexer/...
    ;;
esac
