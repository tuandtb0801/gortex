#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
head=1a729f46f61266d997cdaa198702bebd4a70050d
git fetch -q origin +refs/pull/3666/head:refs/remotes/pr/3666
test "$(git rev-parse refs/remotes/pr/3666)" = "$head"
git worktree add -q --detach "$RUNNER_TEMP/exact" "$head"
cd "$RUNNER_TEMP/exact"
base=$(git merge-base HEAD refs/remotes/origin/main)
git diff --check "$base" HEAD
test -z "$(gofmt -l internal/mcp/arg_conformance_test.go)"
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
tests='TestClosedToolsReceiveUndeclaredArgsUnchanged|TestClosedToolsReadOnlyDeclaredArgs|TestNoToolTypoMatchesAnotherToolsParameter'
case "$PART" in
  1)
    go test "${race[@]}" -tags gortex_mcp_sharded,gortex_mcp_shard1 ./internal/mcp -run "$tests" -count=1 -timeout 45m -v
    go vet ./internal/mcp/...
    go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
    "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners ./internal/mcp/...
    ;;
  2)
    tags=gortex_mcp_sharded,gortex_mcp_shard2
    go test "${race[@]}" -tags "$tags" ./internal/mcp -run "$tests" -count=1 -timeout 45m -v | tee "$RUNNER_TEMP/conformance.log"
    grep -q '^--- PASS: TestClosedToolsReceiveUndeclaredArgsUnchanged ' "$RUNNER_TEMP/conformance.log"
    ;;
  *) exit 2 ;;
esac
