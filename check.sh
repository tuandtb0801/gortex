#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
head=1151749f570596ed5842f5f15f3a682290cb165c
git fetch -q origin +refs/pull/2630/head:refs/remotes/pr/2630
test "$(git rev-parse refs/remotes/pr/2630)" = "$head"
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
  1)
    pkg=indexer
    tests='^(TestBackground(Commit|Dirty)Flip|TestCancelPromotedSelection|TestCheckoutMutation|TestCommitFlip|TestImport(FoldPlanning|Preparation|RoutePrewarm)|TestMutationRouteWait|TestRouteBuildContendedNeedsAQueueAndALiveCheckout|TestRearmedLaneYield|TestReconcileRebuildsRoutedCommit|TestStarvedCycle|TestTheCommitPass|TestTurnOfABuild|TestViewBuildGate|TestWaitingMutations)'
    ;;
  2)
    pkg=mcp
    tests='^(TestBatch(IsRefusedRetryablyWhenRouteMoves|StaysAbortedWhenARetryCouldNotRun)|TestMutationRouteWait|TestReadOnAnUnroutedWorktreeIsStillRefusedAtOnce|TestReadHoldsItsRefusalBackWhileBuildsQueue|TestReadIsAnsweredByARoutePublishedDuringItsWait|TestReadRouteWaitIsBounded|TestPendingBatchStatusIsHeldBackOnlyWhileBuildsQueue|TestRefusedBatchAnswersAttachedRequests|TestSourceWriteCensus|TestAtomicBatch|Test.*Centrality.*Stack|TestSessionToolStatusMatchesTheWholeSurface|TestDetectInjection)'
    ;;
  3)
    pkg=daemon
    ;;
  *) exit 2 ;;
esac
if [[ "$pkg" == daemon ]]; then
  go test "${race[@]}" ./internal/daemon/ -count=1 -timeout 45m
else
  for shard in shard1 shard2; do
    go test "${race[@]}" -tags "gortex_${pkg}_sharded,gortex_${pkg}_$shard" "./internal/$pkg" -run "$tests" -count=1 -timeout 45m -v
  done
fi
if [ "$RUNNER_OS" = Linux ]; then
  go vet "./internal/$pkg/..."
  go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.14.0
  "$(go env GOPATH)/bin/golangci-lint" run --allow-parallel-runners "./internal/$pkg/..."
fi
