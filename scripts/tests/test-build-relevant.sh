#!/usr/bin/env bash
# Tests for scripts/build-relevant.sh. Checks the real build.yml (so the PR skip
# rule is tested against the live trigger list), plus fixture workflows for the
# pattern parser. Needs docker (pinned yq) and jq, like the script itself.
# Run: bash scripts/tests/test-build-relevant.sh
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../build-relevant.sh"
wf="$here/../../.github/workflows/build.yml"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0
failn=0

# check <name> <want-rc> <want-stdout> <workflow> <stdin> [<stderr fragment>]
check() {
  local name=$1 want_rc=$2 want_out=$3 w=$4 input=$5 frag=${6:-} out err rc ok=1
  out=$(printf '%b' "$input" | "$script" "$w" 2>"$tmp/err") && rc=0 || rc=$?
  err=$(cat "$tmp/err")
  [ "$rc" -eq "$want_rc" ] || ok=0
  [ "$out" = "$want_out" ] || ok=0
  if [ -n "$frag" ]; then case "$err" in *"$frag"*) ;; *) ok=0 ;; esac; fi
  if [ "$ok" -eq 1 ]; then pass=$((pass + 1)); echo "ok   $name"
  else failn=$((failn + 1)); echo "FAIL $name (rc=$rc want $want_rc; out='$out' want '$want_out'${frag:+; stderr should contain '$frag'})"; echo "$err" | sed 's/^/     /'; fi
}

# fixture <name> <yaml list items...>: a workflow whose on.push.paths is the given list.
fixture() {
  local f="$tmp/$1.yml"; shift
  { echo "on:"; echo "  push:"; echo "    paths:"; for p in "$@"; do echo "      - \"$p\""; done; } >"$f"
  echo "$f"
}

# --- against the real build.yml ---------------------------------------------------
check "docs-only PR skips"                 0 false "$wf" 'README.md\ndocs/verify.md\n'
check "lint workflow only skips"           0 false "$wf" '.github/workflows/lint.yml\n'
check "Dockerfile change runs"             0 true  "$wf" 'docs/a.md\nimages/alpine/Dockerfile\n'
check "lockfile change runs"               0 true  "$wf" 'requirements/debian-core-amd64.txt\n'
check "build.yml change runs"              0 true  "$wf" '.github/workflows/build.yml\n'
check "publish.yml change runs"            0 true  "$wf" '.github/workflows/publish.yml\n'
check "trivy ignore change runs"           0 true  "$wf" '.trivyignore.yaml\n'
check "grype ignore change runs"           0 true  "$wf" '.grype.yaml\n'
check "expiry script change runs"          0 true  "$wf" 'scripts/check-ignore-expiry.sh\n'
check "this script change runs"            0 true  "$wf" 'scripts/build-relevant.sh\n'
check "gate script change runs"            0 true  "$wf" 'scripts/build-gate.sh\n'
check "no changed files runs (fail toward running)" 0 true "$wf" ''
check "CRLF input still matches"           0 true  "$wf" 'images/debian/Dockerfile\r\n'
check "last line without newline matches"  0 true  "$wf" 'README.md\nimages/ubuntu/Dockerfile'
check "prefix needs the slash (imagesX/)"  0 false "$wf" 'imagesX/Dockerfile\n'
check "exact path is not a prefix"         0 false "$wf" '.grype.yaml.bak\n'
check "nested path under a ** dir runs"    0 true  "$wf" 'images/alpine/sub/dir/file\n'

# --- pattern parser (fixtures) ----------------------------------------------------
check "unsupported glob fails closed" 2 "" "$(fixture star 'images/*.txt')" 'images/a.txt\n' "unsupported path pattern"
check "glob in ** dir fails closed"   2 "" "$(fixture stardir 'im*/**')"    'images/a\n'     "unsupported path pattern"
check "negation fails closed"         2 "" "$(fixture neg '!docs/**')"      'docs/a\n'       "unsupported path pattern"
check "trailing slash fails closed"   2 "" "$(fixture slash 'images/')"     'images/a\n'     "unsupported path pattern"
printf 'on:\n  push:\n    branches: [main]\n' >"$tmp/nopaths.yml"
check "missing on.push.paths fails"   2 "" "$tmp/nopaths.yml" 'images/a\n' "non-empty list of strings"
printf 'on:\n  push:\n    paths: []\n' >"$tmp/empty.yml"
check "empty on.push.paths fails"     2 "" "$tmp/empty.yml"   'images/a\n' "non-empty list of strings"
check "missing workflow file fails"   2 "" "$tmp/nope.yml"    'images/a\n' "no such workflow file"

echo "passed=$pass failed=$failn"
[ "$failn" -eq 0 ]
