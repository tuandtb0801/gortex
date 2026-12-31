#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS="-O2 -g -fno-strict-aliasing" CGO_CXXFLAGS="-O2 -g -fno-strict-aliasing"
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
revision=49896f1d429d1d9ade73b3c54015b671a507bd19
git fetch -q origin +refs/pull/3648/head:refs/remotes/pr/3648
test "$(git rev-parse refs/remotes/pr/3648)" = "$revision"
worktree="$RUNNER_TEMP/lua-external-member-save"
git worktree add -q --detach "$worktree" "$base"
cd "$worktree"
git -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$revision"
test "$(git rev-parse HEAD^{tree})" = 632df991f0422dcebdd754715153a278b705b037
printf '%s' 'from pathlib import Path
import json
import sys

source = Path("internal/indexer/lua_receiver_module_test.go").resolve()
text = source.read_text()
anchor = '"'"'\t\t"library member caller":'"'"'
offset = text.index(anchor)
additional = r'"'"''"'"''"'"'        "competing library member appears": {"spec/another_env.lua", "local lfs = require(\"lfs\")\nlfs.chdir = function(d) end\nreturn {}\n"},
        "library member belongs to a different library": {"spec/env.lua", "local lfs = require(\"posix\")\nlfs.chdir = function(d) end\nfunction lfs.rmdir(d) end\nreturn {}\n"},
'"'"''"'"''"'"'
updated = text[:offset] + additional + text[offset:]
out = Path(sys.argv[1]).resolve()
out.write_text(updated)
Path(sys.argv[2]).write_text(json.dumps({"Replace": {str(source): str(out)}}))
' > "$RUNNER_TEMP/lua-save-fixture.py"
fixture="$RUNNER_TEMP/lua-save-fixture.go"
overlay="$RUNNER_TEMP/lua-save-overlay.json"
python3 -I "$RUNNER_TEMP/lua-save-fixture.py" "$fixture" "$overlay"
gofmt -w "$fixture"
go test -trimpath -overlay "$overlay" ./internal/indexer/ -run '^TestLuaCallFollowsRequiredModule$/^(competing_library_member_appears|library_member_belongs_to_a_different_library)$' -count=1 -v -timeout 10m
