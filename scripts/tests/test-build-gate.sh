#!/bin/sh
# Tests for scripts/build-gate.sh: a table of job results -> expected exit status.
# Run: sh scripts/tests/test-build-gate.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
gate="$here/../build-gate.sh"
pass=0
failn=0

# case <want-rc> <name> <changes> <expiry> <scan> <run> [<message fragment>]
case_() {
  want=$1 name=$2
  out=$(CHANGES_RESULT=$3 EXPIRY_RESULT=$4 SCAN_RESULT=$5 RUN=$6 sh "$gate" 2>&1) && rc=0 || rc=$?
  ok=1
  [ "$rc" -eq "$want" ] || ok=0
  if [ "$ok" -eq 1 ] && [ -n "${7:-}" ]; then
    case "$out" in *"$7"*) ;; *) ok=0 ;; esac
  fi
  if [ "$ok" -eq 1 ]; then pass=$((pass + 1)); echo "ok   $name"
  else failn=$((failn + 1)); echo "FAIL $name (rc=$rc, want $want${7:+, message containing '$7'})"; echo "$out" | sed 's/^/     /'; fi
}

# Passing states.
case_ 0 "matrix ran and passed"                success success success true  "build-gate: OK"
case_ 0 "matrix not needed and skipped"        success success skipped false "build-gate: OK"

# Matrix required but did not pass.
case_ 1 "matrix failed"                        success success failure true  "result is 'failure'"
case_ 1 "matrix cancelled"                     success success cancelled true "result is 'cancelled'"
case_ 1 "matrix skipped although run=true"     success success skipped true  "required (run=true)"

# Matrix should have been skipped but was not.
case_ 1 "run=false yet matrix result success"  success success success false "should have been skipped"

# Upstream jobs.
case_ 1 "changes failed (matrix skipped)"      failure success skipped ""    "changes job result is 'failure'"
case_ 1 "changes cancelled"                    cancelled success skipped ""  "changes job result is 'cancelled'"
case_ 1 "ignore-expiry failed (matrix skipped)" success failure skipped true "ignore-expiry result is 'failure'"
case_ 1 "ignore-expiry failed, run=false"      success failure skipped false "ignore-expiry result is 'failure'"

# Malformed inputs fail closed.
case_ 1 "run output empty"                     success success skipped ""    "neither true nor false"
case_ 1 "run output odd value"                 success success success TRUE  "neither true nor false"
case_ 1 "all results empty"                    "" "" "" ""                   "changes job result is ''"

echo "passed=$pass failed=$failn"
[ "$failn" -eq 0 ]
