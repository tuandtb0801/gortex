#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
head=f1c81b4fff2a56494b4167620f662fa50526ac29
git fetch -q origin +refs/pull/3620/head:refs/remotes/pr/3620
test "$(git rev-parse refs/remotes/pr/3620)" = "$head"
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
    go vet ./internal/resolver/ ./internal/parser/languages/
    go test "${race[@]}" ./internal/resolver/ ./internal/parser/languages/ -count=1 -timeout 45m
    go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
    "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners ./internal/resolver/ ./internal/parser/languages/ ;;
  *) exit 2 ;;
esac
