#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
number=3677
head=adced69f87a0b52370da4c259f7b0c96e779cb5d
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
pattern="Facade.*(Option|Guard|Reject)|AnalyzeKindOptions|AnalyzeOptionOfAnotherKind|Capabilities.*(Option|Guard)"
case "$PART" in
  1|2)
    shard=$PART
    go test "${race[@]}" -tags "gortex_mcp_sharded,gortex_mcp_shard$shard" ./internal/mcp -run "$pattern" -count=1 -timeout 50m -v
    if [ "$PART" = 1 ]; then
      go test "${race[@]}" ./cmd/gortex/ -run "Analyze|Capabilities|Facade|UnknownOption" -count=1 -timeout 50m -v
    fi
    if [ "$PART" = 2 ] && [ "$RUNNER_OS" = "Linux" ]; then
      go vet ./internal/mcp/... ./cmd/gortex/...
      go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
      "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners ./internal/mcp/... ./cmd/gortex/...
    fi
    ;;
  *) exit 2 ;;
esac
