#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS="-O2 -g -fno-strict-aliasing" CGO_CXXFLAGS="-O2 -g -fno-strict-aliasing"
revision=49896f1d429d1d9ade73b3c54015b671a507bd19
git fetch -q origin +refs/pull/3648/head:refs/remotes/pr/3648
test "$(git rev-parse refs/remotes/pr/3648)" = "$revision"
worktree="$RUNNER_TEMP/lua-required-module-exact"
git worktree add -q --detach "$worktree" "$revision"
cd "$worktree"
race=(-race -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
printf '%s
' "Exact contributor head: $(git rev-parse HEAD)"
go_files=()
while IFS= read -r name; do
  if [[ -f "$name" ]]; then go_files+=("$name"); fi
done < <(git diff --name-only "$(git merge-base HEAD origin/main)" HEAD -- '*.go')
test -z "$(gofmt -l "${go_files[@]}")"
case "$PART" in
  1)
    go test -trimpath "${race[@]}" ./internal/graph/ ./internal/parser/languages/ ./internal/resolver/ -count=1 -timeout 45m
    go vet ./internal/graph/ ./internal/parser/languages/ ./internal/resolver/ ;;
  2)
    for shard in shard1 shard2; do
      tags="gortex_indexer_sharded,gortex_indexer_$shard"
      go test -trimpath "${race[@]}" -tags "$tags" ./internal/indexer/ -run '^(TestLuaCallFollowsRequiredModule|Test.*Extractor[Ee]poch|Test.*ExtractorVersion)$' -count=1 -timeout 40m
      go vet -tags "$tags" ./internal/indexer/
    done
    go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
    lint="$(go env GOPATH)/bin/golangci-lint"
    "$lint" version
    "$lint" run --allow-parallel-runners ./internal/graph/ ./internal/parser/languages/ ./internal/resolver/ ./internal/indexer/ ;;
  *) exit 2 ;;
esac
