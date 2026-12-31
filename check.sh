#!/bin/bash
set -euo pipefail
export CGO_ENABLED=1 CGO_CFLAGS='-O2 -g -fno-strict-aliasing' CGO_CXXFLAGS='-O2 -g -fno-strict-aliasing'
test "$(uname -s)" = Darwin
test "$(uname -m)" = arm64
sysctl -n machdep.cpu.brand_string
base=59dac01f89f492b1c5be22ef3a1e0504fe8f1221
pin=a98aeaccacd39cf753e0e3db7a4bcf41219ab7ac
fixture=49574856aae9455beb6ba9d3b412262f858d50d6
root="$RUNNER_TEMP/manifest-save-benchmark"
mkdir -p "$root/src"
git fetch -q origin +refs/pull/3577/head:refs/remotes/pr/3577
test "$(git rev-parse refs/remotes/pr/3577)" = "$pin"
for side in base pr; do git worktree add -q --detach "$root/$side" "$base"; done
git -C "$root/pr" -c user.name=Validation -c user.email=validation@example.invalid -c commit.gpgsign=false merge -q --no-ff --no-edit "$pin"
test "$(git -C "$root/pr" rev-parse HEAD^{tree})" = 7d313b0bdcd6827e3de366709358f2a50038fc47
curl -fsSL --retry 2 "https://codeload.github.com/typeorm/typeorm/tar.gz/$fixture" -o "$root/source.tgz"
gzip -dc "$root/source.tgz" > "$root/source.tar"
test "$(git get-tar-commit-id < "$root/source.tar")" = "$fixture"
tar -xf "$root/source.tar" -C "$root/src" --strip-components=1
grep -q 'Workspace root for the TypeORM repository' "$root/src/package.json"
grep -q 'abbrev@1.1.1' "$root/src/pnpm-lock.yaml"
printf '%s' 'package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"time"

	"github.com/zzet/gortex/pkg/gortex"
)

const sampleCount = 9

type workload struct {
	name string
	edit func([]byte, int) []byte
}

func substitute(data []byte, old, updated string, count int) []byte {
	result := bytes.Replace(data, []byte(old), []byte(updated), count)
	if bytes.Equal(data, result) {
		log.Fatalf("fixture no longer contains %q", old)
	}
	return result
}

func describing(data []byte, i int) []byte {
	return substitute(data, "Workspace root for the TypeORM repository", fmt.Sprintf("Workspace root for the TypeORM repository, pass %d", i), 1)
}

func npmAddition(data []byte, i int) []byte {
	return substitute(data, "\"devDependencies\": {\n", fmt.Sprintf("\"devDependencies\": {\n    \"gortex-review-local-%02d\": \"1.0.0\",\n", i), 1)
}

func npmVersion(data []byte, i int) []byte {
	return substitute(data, "\"mocha\": \"^12.0.3\"", fmt.Sprintf("\"mocha\": \"^12.0.%d\"", i+10), 1)
}

func appendToCopy(data, suffix []byte) []byte {
	return append(bytes.Clone(data), suffix...)
}

func pnpmAddition(data []byte, i int) []byte {
	const packageEntry = "  abbrev@1.1.1:\n"
	const snapshotEntry = "  abbrev@1.1.1: {}\n"
	name := fmt.Sprintf("gortex-review-local-%02d", i)
	withPackage := substitute(data, packageEntry, fmt.Sprintf("  %s@1.0.0:\n    resolution: {tarball: https://example.invalid/%s.tgz}\n\n%s", name, name, packageEntry), 1)
	return substitute(withPackage, snapshotEntry, fmt.Sprintf("  %s@1.0.0: {}\n\n%s", name, snapshotEntry), 1)
}

func pnpmVersion(data []byte, i int) []byte {
	version := fmt.Sprintf("9000.0.%d", i)
	updated := substitute(data, "abbrev@1.1.1", "abbrev@"+version, -1)
	return substitute(updated, "abbrev: 1.1.1", "abbrev: "+version, -1)
}

func checked(err error) {
	if err != nil {
		log.Fatal(err)
	}
}

func measure(engine *gortex.Engine, root, filename string, work []workload) {
	path := filepath.Join(root, filename)
	original, err := os.ReadFile(path)
	checked(err)
	write := func(content []byte, sequence int) {
		checked(os.WriteFile(path, content, 0o644))
		stamp := time.Now().Add(time.Duration(sequence) * time.Second)
		checked(os.Chtimes(path, stamp, stamp))
	}
	for _, w := range work {
		for sample := 0; sample < sampleCount; sample++ {
			// Restore the common input before each measurement. The write and
			// restoration are outside the measured IndexFile call.
			write(original, sampleCount+sample)
			checked(engine.IndexFile(path))
			value := w.edit(original, sample)
			if filename == "package.json" && !json.Valid(value) {
				log.Fatalf("%s produced invalid JSON", w.name)
			}
			write(value, 2*sampleCount+sample)
			start := time.Now()
			err := engine.IndexFile(path)
			elapsed := time.Since(start)
			checked(err)
			fmt.Printf("sample %s %s %d %.6f\n", filename, w.name, sample, float64(elapsed)/float64(time.Millisecond))
		}
		write(original, 1)
		checked(engine.IndexFile(path))
	}
}

func main() {
	if len(os.Args) != 3 {
		log.Fatal("usage: indexfile <isolated-fixture-root> <store>")
	}
	root, store := os.Args[1], os.Args[2]
	engine, err := gortex.New(gortex.WithWorkers(1), gortex.WithStorePath(store))
	checked(err)
	defer func() { checked(engine.Close()) }()
	_, err = engine.Index(root)
	checked(err)
	measure(engine, root, "package.json", []workload{
		{"identical", func(data []byte, _ int) []byte { return data }},
		{"description", describing},
		{"add-dependency", npmAddition},
		{"version", npmVersion},
	})
	measure(engine, root, "pnpm-lock.yaml", []workload{
		{"identical", func(data []byte, _ int) []byte { return data }},
		{"whitespace", func(data []byte, _ int) []byte { return appendToCopy(data, []byte("\n")) }},
		{"add-dependency", pnpmAddition},
		{"version", pnpmVersion},
	})
}
' >"$root/measure.go"
printf '%s' 'from collections import defaultdict
from pathlib import Path
import math
import statistics
import sys

root = Path(sys.argv[1])
arms = {}
for arm in ("base-1", "pr-1", "base-2", "pr-2"):
    values = defaultdict(list)
    for line in (root / arm / "samples").read_text().splitlines():
        marker, manifest, case, sample, milliseconds = line.split()
        assert marker == "sample"
        sample = int(sample)
        series = values[manifest, case]
        assert sample == len(series)
        series.append(float(milliseconds))
    assert len(values) == 8 and all(len(series) == 9 for series in values.values())
    arms[arm] = {case: series[2:] for case, series in values.items()}

def p95(data):
    return sorted(data)[math.ceil(0.95 * len(data)) - 1]

for manifest, case in sorted(arms["base-1"]):
    key = manifest, case
    b1, b2, p1, p2 = (arms[arm][key] for arm in ("base-1", "base-2", "pr-1", "pr-2"))
    base, pr = b1+b2, p1+p2
    med_base, med_pr = statistics.median(base), statistics.median(pr)
    limit = {"add-dependency": max(1.10*med_base, med_base+10), "version":500}.get(case)
    pairs = [statistics.median(p)-statistics.median(b) for b,p in ((b1,p1),(b2,p2))]
    print(manifest, case, f"median {med_base:.3f} -> {med_pr:.3f} ms",
          f"p95 {p95(base):.3f} -> {p95(pr):.3f} ms",
          f"pair median changes {pairs[0]:+.3f}, {pairs[1]:+.3f} ms",
          (f"preset limit {limit:.3f} ms {'"'"'PASS'"'"' if med_pr <= limit else '"'"'FAIL'"'"'}" if limit is not None
           else "ordinary-control: compare both pairs and within-arm spread"))
print("RESULT real TypeORM timed saves recorded; confirm restart and link control before disposition")
' >"$root/judge.py"
gofmt -w "$root/measure.go"
test -z "$(gofmt -l "$root/measure.go")"
for side in base pr; do
  (cd "$root/$side" && go build -trimpath -buildvcs=false -o "$root/$side.bin" "$root/measure.go")
done
for arm in base-1 pr-1 pr-2 base-2; do
  label=${arm%-*}
  mkdir -p "$root/$arm/tree"
  cp -R "$root/src/." "$root/$arm/tree/"
  "$root/$label.bin" "$root/$arm/tree" "$root/$arm/graph.sqlite" >"$root/$arm/samples" 2>"$root/$arm/stderr" || {
    tail -25 "$root/$arm/stderr"
    exit 1
  }
  printf 'ARM %s
' "$arm"
  cat "$root/$arm/samples"
done
python3 -I "$root/judge.py" "$root"
