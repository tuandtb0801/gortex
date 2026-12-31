#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
head=c72bf20760cc31ae6053bb5a838fda014b0c4faa
git fetch -q origin +refs/pull/3337/head:refs/remotes/pr/3337
test "$(git rev-parse refs/remotes/pr/3337)" = "$head"
git worktree add -q --detach "$RUNNER_TEMP/exact" "$head"
cd "$RUNNER_TEMP/exact"
mb=$(git merge-base HEAD refs/remotes/origin/main)
git diff --check "$mb" HEAD
mapfile -d '' -t gofiles < <(git diff --name-only --diff-filter=ACMRT -z "$mb" HEAD -- '*.go')
test -z "$(gofmt -l "${gofiles[@]}")"
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
case "$PART" in
  1|2)
    tags="gortex_indexer_sharded,gortex_indexer_shard$PART"
    names=$(git diff --function-context "$mb" HEAD -- 'internal/indexer/*_test.go' | awk '/^[ +]func Test[A-Za-z0-9_]+[(]/ {sub(/^[ +]func /,""); sub(/[(].*/,""); print}' | sort -u | paste -sd '|' -)
    test -n "$names"
    go vet -tags "$tags" ./internal/indexer/
    go test "${race[@]}" -tags "$tags" ./internal/indexer/ -run "^($names)\$" -count=1 -timeout 45m
    if [[ "$PART" = 1 ]]; then
      go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
      "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners ./internal/indexer/
    fi ;;
  3)
    go vet ./internal/artifacts/ ./internal/graph/ ./internal/graph/store_sqlite/
    go test "${race[@]}" ./internal/artifacts/ ./internal/graph/ ./internal/graph/store_sqlite/ -count=1 -timeout 45m
    go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
    "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners ./internal/artifacts/ ./internal/graph/ ./internal/graph/store_sqlite/ ;;
  *) exit 2 ;;
esac
