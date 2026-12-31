#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS="-O2 -g -fno-strict-aliasing" CGO_CXXFLAGS="-O2 -g -fno-strict-aliasing"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
head=9663278e85bc36633d06616ec27c48f7e3546efd
scope=7c4b87fac46b4ecfaa1e91c81eb1d8de20042b85
git fetch -q origin +refs/pull/3480/head:refs/remotes/pr/3480 +refs/pull/3642/head:refs/remotes/pr/3642
test "$(git rev-parse refs/remotes/pr/3480)" = "$head"
test "$(git rev-parse refs/remotes/pr/3642)" = "$scope"
if [ "$PART" -eq 1 ]; then
  git worktree add -q --detach "$RUNNER_TEMP/field" "$head"
  cd "$RUNNER_TEMP/field"
  base=$(git merge-base "$base" "$head")
else
  git worktree add -q --detach "$RUNNER_TEMP/field" "$base"
  cd "$RUNNER_TEMP/field"
  git -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$scope"
  base=$(git rev-parse HEAD)
  if git -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge --no-commit --no-ff "$head"; then
    echo "Expected precisely the known prior-reuse merge conflict" >&2; exit 1
  fi
  test "$(git diff --diff-filter=U --name-only)" = internal/resolver/fn_value_prior.go
  test "$(git rev-parse :1:internal/resolver/fn_value_prior.go)" = f68c76a00908b60713e3780aec2d92069fb8a61c
  test "$(git rev-parse :2:internal/resolver/fn_value_prior.go)" = 43fdc1ea7f612fd8a2254e8b6a09487c9c468d32
  test "$(git rev-parse :3:internal/resolver/fn_value_prior.go)" = a4a32a5ac429c59eb7b6862ed234535669cb31c4
  python3 -c 'from pathlib import Path; import re; p=Path("internal/resolver/fn_value_prior.go"); s=p.read_text(); pattern=r"(?ms)^<{7}[^\n]*\n.*?^={7}\n(.*?)^>{7}[^\n]*\n"; m=re.search(pattern,s); assert m and len(re.findall(pattern,s))==1; incoming=m[1]; assert "p.reusable(edge, name, changed)" in incoming and "fn_value_offset" in incoming; incoming=incoming.replace("p.reusable(edge, name, changed)", "p.reusable(edge, name, changed, count)"); p.write_text(s[:m.start()]+incoming+s[m.end():])'
  gofmt -w internal/resolver/fn_value_prior.go
  git add internal/resolver/fn_value_prior.go
  git -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false commit -qm "Compare scoped callback resolution and field evidence"
fi
git diff --check "$base" HEAD
mapfile -d "" -t files < <(git diff --name-only --diff-filter=ACMRT -z "$base" HEAD -- "*.go")
test "${#files[@]}" -gt 0
test -z "$(gofmt -l "${files[@]}")"
race=(-race -trimpath -gcflags=modernc.org/sqlite/lib=-race=false -gcflags=modernc.org/libc/...=-race=false)
go test "${race[@]}" ./internal/resolver/... ./internal/semantic/goanalysis/... -count=1 -timeout 35m
for variant in shard1 shard2; do
  go test "${race[@]}" -tags "gortex_indexer_sharded,gortex_indexer_$variant" ./internal/indexer -run "Test(FnValue|GoFieldCallback|CallbackGate)" -count=1 -timeout 35m -v
done
if [ "$PART" -eq 1 ]; then
  go vet ./internal/resolver/... ./internal/semantic/goanalysis/... ./internal/indexer/...
  go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
  "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners ./internal/resolver/... ./internal/semantic/goanalysis/... ./internal/indexer/...
fi
