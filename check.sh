#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
number=3577
head=a98aeaccacd39cf753e0e3db7a4bcf41219ab7ac
git fetch -q origin "+refs/pull/$number/head:refs/remotes/pr/$number"
test "$(git rev-parse "refs/remotes/pr/$number")" = "$head"
git worktree add -q --detach "$RUNNER_TEMP/exact" "$head"
cd "$RUNNER_TEMP/exact"
base=$(git merge-base HEAD refs/remotes/origin/main)
git diff --check "$base" HEAD
mapfile -d '' -t gofiles < <(git diff --name-only --diff-filter=ACMRT -z "$base" HEAD -- '*.go')
test "${#gofiles[@]}" -gt 0
unformatted=$(gofmt -l "${gofiles[@]}")
test -z "$unformatted" || { printf '%s\n' "$unformatted"; exit 1; }
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
case "$PART" in
  1|2)
    go test "${race[@]}" -tags "gortex_indexer_sharded,gortex_indexer_shard$PART" ./internal/indexer -run "Manifest|SaveManifest|Cargo|WorkspaceMembership|ModuleDelta" -count=1 -timeout 50m -v
    ;;
  3)
    go test "${race[@]}" ./internal/graph/store_sqlite -run "ModuleDelta|ModuleLinks|DerivationStamp" -count=1 -timeout 45m -v
    go vet ./internal/indexer/... ./internal/graph/store_sqlite/...
    go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
    "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners ./internal/indexer/... ./internal/graph/store_sqlite/...
    ;;
  *) exit 2 ;;
esac
