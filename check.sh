#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS="-O2 -g -fno-strict-aliasing" CGO_CXXFLAGS="-O2 -g -fno-strict-aliasing"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
head=caa413c6cd976aa074f90762f45fccaa26bdcee1
git fetch -q origin +refs/pull/3566/head:refs/remotes/pr/3566
test "$(git rev-parse refs/remotes/pr/3566)" = "$head"
test "$(git merge-tree --write-tree "$base" "$head")" = a31b0f365649e6e2386c38391c3f61b966c54e93
base=$(git merge-base "$base" "$head")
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
  if [ "$package" = indexer ]; then tests="${tests:+$tests|}Test.*(Trigram|Grep|TextSearch)"; else tests="${tests:+$tests|}Test.*(SearchText|Grep|Explore)"; fi
  printf "Checking %s %s %s\n" "$package" "$selected" "$tests"
  go test "${race[@]}" -tags "gortex_${package}_sharded,gortex_${package}_$selected" "./internal/$package" -run "^($tests)$" -count=1 -timeout 45m -v
}
lint() {
  go vet "$@"
  go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
  "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners --concurrency=2 "$@"
}
case "$PART" in
  1) shard indexer shard1; shard indexer shard2; if [ "$RUNNER_OS" = Linux ]; then lint ./internal/indexer/...; fi ;;
  2) shard mcp shard1; shard mcp shard2; if [ "$RUNNER_OS" = Linux ]; then lint ./internal/mcp/...; fi ;;
  3) go test "${race[@]}" ./internal/search/... -count=1 -timeout 45m; if [ "$RUNNER_OS" = Linux ]; then lint ./internal/search/...; fi ;;
  *) exit 2 ;;
esac
