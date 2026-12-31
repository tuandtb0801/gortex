#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
head=23b149439daa8a86cab974aa236ba412a83942d8
git fetch -q origin +refs/pull/3481/head:refs/remotes/pr/3481
test "$(git rev-parse refs/remotes/pr/3481)" = "$head"
git worktree add -q --detach "$RUNNER_TEMP/exact" "$head"
cd "$RUNNER_TEMP/exact"
base=$(git merge-base HEAD refs/remotes/origin/main)
git diff --check "$base" HEAD
mapfile -d '' -t gofiles < <(git diff --name-only --diff-filter=ACMRT -z "$base" HEAD -- '*.go')
test "${#gofiles[@]}" -gt 0
test -z "$(gofmt -l "${gofiles[@]}")"
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
new_tests='TestCommitLayerIndirectMutationsMatchCleanIndex|TestComposedMutationReaderEdgeCases'
neighbor_tests='TestIndirectMutationProjectionMatchesFullDecode|TestSynthesizeCapabilityEdges|TestPartialCapabilityEdgesReconcileBoundedReceiverFrontier'
case "$PART" in
  1)
    tags=gortex_indexer_sharded,gortex_indexer_shard1
    go test -trimpath -tags "$tags" ./internal/indexer -run "$new_tests" -list '^Test' | tee "$RUNNER_TEMP/test-list.txt"
    grep -qx TestCommitLayerIndirectMutationsMatchCleanIndex "$RUNNER_TEMP/test-list.txt"
    grep -qx TestComposedMutationReaderEdgeCases "$RUNNER_TEMP/test-list.txt"
    go test "${race[@]}" -tags "$tags" ./internal/indexer -run "$new_tests|$neighbor_tests" -count=1 -timeout 45m -v
    ;;
  2)
    tags=gortex_indexer_sharded,gortex_indexer_shard2
    go test "${race[@]}" -tags "$tags" ./internal/indexer -run "$neighbor_tests" -count=1 -timeout 45m -v
    go vet ./internal/indexer/... ./internal/graph/... ./internal/graphview/...
    go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
    "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners ./internal/indexer/... ./internal/graph/... ./internal/graphview/...
    ;;
  3) go test "${race[@]}" ./internal/graph/ ./internal/graphview/ -count=1 -timeout 50m ;;
  4) go test "${race[@]}" ./internal/graph/store_sqlite/ -count=1 -timeout 55m ;;
  *) exit 2 ;;
esac
