#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
head=614c68705ad942d822aa50bbcdde1605c18fe3ba
git fetch -q origin +refs/pull/3608/head:refs/remotes/pr/3608
test "$(git rev-parse refs/remotes/pr/3608)" = "$head"
git worktree add -q --detach "$RUNNER_TEMP/exact" "$head"
cd "$RUNNER_TEMP/exact"
mb=$(git merge-base HEAD refs/remotes/origin/main)
git diff --check "$mb" HEAD
mapfile -d '' -t gofiles < <(git diff --name-only --diff-filter=ACMRT -z "$mb" HEAD -- '*.go')
test -z "$(gofmt -l "${gofiles[@]}")"
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
case "$PART" in
  1)
    go test "${race[@]}" ./internal/graph/ ./internal/parser/languages/ -count=1 -timeout 45m
    go vet ./internal/graph/ ./internal/parser/languages/
    go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
    "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners ./internal/graph/ ./internal/parser/languages/ ./internal/resolver/ ./internal/indexer/ ./internal/semantic/tstypes/
    ;;
  2)
    go vet ./internal/resolver/ ./internal/semantic/tstypes/
    go test "${race[@]}" ./internal/resolver/ ./internal/semantic/tstypes/ -count=1 -timeout 45m
    ;;
  3|4)
    shard=$((PART-2))
    tags="gortex_indexer_sharded,gortex_indexer_shard$shard"
    go vet -tags "$tags" ./internal/indexer/
    go test "${race[@]}" -tags "$tags" ./internal/indexer/ -run '^(TestJavaAnonymousComparatorFreshAndSave|TestJavaQualifiedStaticCallFreshAndSave|TestJavaQualifiedCallKeepsItsOverload|TestStaleLangsDetection)$' -count=1 -timeout 45m
    ;;
  *) exit 2 ;;
esac
