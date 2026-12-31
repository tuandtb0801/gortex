#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
head=1151749f570596ed5842f5f15f3a682290cb165c
git fetch -q origin +refs/pull/2630/head:refs/remotes/pr/2630
test "$(git rev-parse refs/remotes/pr/2630)" = "$head"
git worktree add -q --detach "$RUNNER_TEMP/exact" "$head"
cd "$RUNNER_TEMP/exact"
base=$(git merge-base HEAD refs/remotes/origin/main)
git diff --check "$base" HEAD
mapfile -d '' -t gofiles < <(git diff --name-only --diff-filter=ACMRT -z "$base" HEAD -- '*.go')
test "${#gofiles[@]}" -gt 0
unformatted=$(gofmt -l "${gofiles[@]}")
test -z "$unformatted" || { printf '%s\n' "$unformatted"; exit 1; }
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
tests='^(TestStackedAdjacencyMemoRanksLikeTheViewReader|TestSymbolSearchRanksAlikeThroughTheStackedMemo|TestStackedAdjacencyMemoNeverKeepsAnUnfinishedBatch)$'
go test "${race[@]}" ./internal/mcp/ -run "$tests" -count=1 -timeout 15m -v
