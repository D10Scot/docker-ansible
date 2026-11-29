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

# check <name> <want-rc> <want-stdout> <workflow(s), space-separated> <stdin> [<stderr fragment>]
# <stdin> is written with \n separators for readability and fed to the script
# NUL-separated, as `git diff -z` produces it.
check() {
  local name=$1 want_rc=$2 want_out=$3 w=$4 input=$5 frag=${6:-} out err rc ok=1
  local -a wfs
  read -r -a wfs <<<"$w"
  out=$(printf '%b' "$input" | tr '\n' '\0' | "$script" "${wfs[@]}" 2>"$tmp/err") && rc=0 || rc=$?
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
check "last record without terminator matches" 0 true "$wf" 'README.md\nimages/ubuntu/Dockerfile'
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
check "plus sign fails closed"        2 "" "$(fixture plus 'images/a+b')" 'images/a\n' "unsupported path pattern"

# --- base and PR workflow lists are unioned ----------------------------------------
base=$(fixture base 'images/**' 'secret-input.txt')
pr=$(fixture pr 'images/**')
# Both orders: a path present in only one file must count whichever position it has.
check "union: path only in 1st file counts"  0 true  "$base $pr" 'secret-input.txt\n'
check "union: path only in 2nd file counts"  0 true  "$pr $base" 'secret-input.txt\n'
check "union: unrelated path still skips"          0 false "$base $pr" 'docs/x.md\n'

# --- real `git diff -z` output (no C-quoting) ---------------------------------------
# Without -z, git quotes these names ("images/caf\303\251.sh") and they would match no
# pattern. Feed the script exactly what the workflow's Decide step produces.
repo="$tmp/repo"
git init -q "$repo"
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m base
gitcase() {
  local name=$1 want=$2 file=$3 out rc
  git -C "$repo" checkout -q --detach HEAD
  mkdir -p "$repo/$(dirname "$file")"
  printf 'x\n' >"$repo/$file"
  git -C "$repo" add -A
  git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q -m "$name"
  out=$(git -C "$repo" diff -z --name-only --no-renames HEAD^1 HEAD | "$script" "$wf" 2>"$tmp/err") && rc=0 || rc=$?
  if [ "$rc" -eq 0 ] && [ "$out" = "$want" ]; then pass=$((pass + 1)); echo "ok   $name"
  else failn=$((failn + 1)); echo "FAIL $name (rc=$rc; out='$out' want '$want')"; sed 's/^/     /' "$tmp/err"; fi
  git -C "$repo" reset -q --hard HEAD^1
}
gitcase "git: non-ASCII name under images/ runs" true  "images/alpine/café.sh"
gitcase "git: double quote in name runs"        true  'images/alpine/a"b'
gitcase "git: backslash in name runs"           true  'images/alpine/a\b'
gitcase "git: newline in name runs"             true  $'images/alpine/new\nline'
gitcase "git: non-ASCII docs file skips"        false "docs/café.md"
# A rename out of images/: --no-renames lists the deleted side too.
git -C "$repo" checkout -q --detach HEAD
mkdir -p "$repo/images/alpine"; printf 'x\n' >"$repo/images/alpine/moved.sh"
git -C "$repo" add -A; git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q -m add
mkdir -p "$repo/docs"; git -C "$repo" mv images/alpine/moved.sh docs/moved.sh
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q -m mv
out=$(git -C "$repo" diff -z --name-only --no-renames HEAD^1 HEAD | "$script" "$wf" 2>/dev/null) || true
if [ "$out" = true ]; then pass=$((pass + 1)); echo "ok   git: rename out of images/ runs"
else failn=$((failn + 1)); echo "FAIL git: rename out of images/ runs (out='$out')"; fi

# --- newline-separated input by mistake fails toward running -------------------------
out=$(printf 'docs/a.md\nimages/alpine/x\n' | "$script" "$wf" 2>/dev/null) || true
if [ "$out" = true ]; then pass=$((pass + 1)); echo "ok   newline-separated input (caller bug) still runs"
else failn=$((failn + 1)); echo "FAIL newline-separated input (caller bug) still runs (out='$out')"; fi

# --- the workflow's own Decide step, extracted from build.yml ------------------------
# Runs the exact `run:` text of the changes job on synthetic 2-parent merge commits,
# so a regression in the workflow line (dropping -z, or the base-file argument) is
# caught, not just one in the script.
YQ_IMAGE=$(sed -n 's/^YQ_IMAGE="\(.*\)"$/\1/p' "$script")
root=$(cd "$here/../.." && pwd)
docker run --rm -i --network none "$YQ_IMAGE" '.jobs.changes.steps[] | select(.id == "decide") | .run' \
  <"$wf" >"$tmp/decide.sh"
decide_text() { # decide_text <name> <fixed string that must appear in the step>
  if grep -qF -- "$2" "$tmp/decide.sh"; then pass=$((pass + 1)); echo "ok   $1"
  else failn=$((failn + 1)); echo "FAIL $1 (Decide step lacks: $2)"; fi
}
decide_text "Decide step diffs with -z"                  'git diff -z --name-only --no-renames HEAD^1 HEAD'
# The union cannot be pinned behaviourally: a PR that edits on.push.paths changes
# build.yml, which is itself a listed path. So check that the script call names the
# base copy (order-independent).
if grep -E 'build-relevant\.sh .*"\$RUNNER_TEMP/build\.base\.yml"' "$tmp/decide.sh" | grep -qF '.github/workflows/build.yml'; then
  pass=$((pass + 1)); echo "ok   Decide step passes the base workflow too"
else failn=$((failn + 1)); echo "FAIL Decide step passes the base workflow too (no build-relevant.sh call naming build.base.yml and build.yml)"; fi
G=(git -c user.name=t -c user.email=t@example.invalid)
decide() { # decide <name> <want run= | rc1> <shell cmds applied on the PR branch | nomerge>
  local name=$1 want=$2 cmds=$3 d out rt rc
  d=$(mktemp -d "$tmp/dec.XXXX"); git init -q -b base "$d"
  git -C "$root" ls-files -z | (cd "$root" && xargs -0 tar -cf -) | tar -x -C "$d"
  (cd "$d" && git add -A && "${G[@]}" commit -q -m base) >/dev/null
  if [ "$cmds" = nomerge ]; then
    # Linear history with a parent (as if the head SHA were checked out instead of the
    # merge ref): HEAD^1 exists, so only the parent-count guard can stop it.
    (cd "$d" && echo x >images/zz.txt && git add -A && "${G[@]}" commit -q -m linear) >/dev/null
  else
    (cd "$d" && git checkout -q -b pr && eval "$cmds" && git add -A && "${G[@]}" commit -q -m pr \
      && git checkout -q base && "${G[@]}" commit -q --allow-empty -m moved \
      && "${G[@]}" merge -q --no-ff pr -m merge) >/dev/null
  fi
  out=$(mktemp "$tmp/out.XXXX"); rt=$(mktemp -d "$tmp/rt.XXXX")
  (cd "$d" && RUNNER_TEMP=$rt GITHUB_OUTPUT=$out EVENT=pull_request bash -e "$tmp/decide.sh") >"$tmp/declog" 2>&1 && rc=0 || rc=$?
  if [ "$want" = rc1 ]; then
    if [ "$rc" -ne 0 ] && grep -qF 'expected the PR merge commit' "$tmp/declog"; then pass=$((pass + 1)); echo "ok   $name"
    else failn=$((failn + 1)); echo "FAIL $name (rc=$rc; want failure from the merge-commit guard)"; tail -3 "$tmp/declog" | sed 's/^/     /'; fi
  elif [ "$rc" -eq 0 ] && [ "$(cat "$out")" = "run=$want" ]; then pass=$((pass + 1)); echo "ok   $name"
  else failn=$((failn + 1)); echo "FAIL $name (rc=$rc, output '$(cat "$out")', want run=$want)"; sed 's/^/     /' "$tmp/declog" | tail -5; fi
}
decide "Decide: docs-only PR skips"                    false 'echo x >>docs/verify.md'
decide "Decide: images file listed after a docs file"  true  'echo x >>docs/verify.md; echo x >images/zz.txt'
decide "Decide: non-ASCII name under images/ runs"     true  "echo x >'images/alpine/café.sh'"
decide "Decide: rename out of images/ runs"            true  'git mv images/alpine/Dockerfile docs/Dockerfile.old'
decide "Decide: linear (non-merge) HEAD fails closed"  rc1   nomerge

echo "passed=$pass failed=$failn"
[ "$failn" -eq 0 ]
