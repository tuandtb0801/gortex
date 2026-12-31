#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS="-O2 -g -fno-strict-aliasing" CGO_CXXFLAGS="-O2 -g -fno-strict-aliasing"
main=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
case "$PART" in
  1) pr=3661; head=29e7e9b6fac71d8d3c2153fd0b1657368292b630; pkgs=(./internal/parser/languages ./internal/resolver/...) ;;
  2) pr=3662; head=07350c57c37d99843aeae7e539109b85b0834fd9; pkgs=(./internal/parser/languages) ;;
  *) exit 2 ;;
esac
git fetch -q origin "+refs/pull/$pr/head:refs/remotes/pr/$pr"
test "$(git rev-parse "refs/remotes/pr/$pr")" = "$head"
git worktree add -q --detach "$RUNNER_TEMP/exact" "$head"
cd "$RUNNER_TEMP/exact"
base=$(git merge-base HEAD "$main")
git diff --check "$base" HEAD
mapfile -d "" -t files < <(git diff --name-only --diff-filter=ACMRT -z "$base" HEAD -- "*.go")
test "${#files[@]}" -gt 0
test -z "$(gofmt -l "${files[@]}")"
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
go test "${race[@]}" "${pkgs[@]}" -count=1 -timeout 45m
for shard in shard1 shard2; do
  go test "${race[@]}" -tags "gortex_indexer_sharded,gortex_indexer_$shard" ./internal/indexer -run "Test(Mojo|SAS|Sas|ContractLanguageVersions|ExtractorVersion|StaleLangsDetection)" -count=1 -timeout 45m -v
done
go vet "${pkgs[@]}" ./internal/indexer/...
go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
"$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners "${pkgs[@]}" ./internal/indexer/...
