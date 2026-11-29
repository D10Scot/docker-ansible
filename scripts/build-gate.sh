#!/bin/sh
# The single required check for build.yml (`build-gate`): turn the results of the
# jobs it needs into one pass/fail.
#
# Inputs (environment, from `needs.<job>.result` / outputs):
#   CHANGES_RESULT  result of the `changes` job
#   EXPIRY_RESULT   result of the `ignore-expiry` job
#   SCAN_RESULT     result of the `build-scan` matrix
#   RUN             `changes` output: `true` (matrix required) or `false`
#
# Passes only when `changes` and `ignore-expiry` succeeded AND either the matrix
# succeeded, or it was skipped because `changes` said it was not needed. Anything
# else (failure, cancelled, an unexpected skip, a missing or odd value) fails.
set -eu

fail() { echo "build-gate: FAIL: $*" >&2; exit 1; }

changes=${CHANGES_RESULT:-}
expiry=${EXPIRY_RESULT:-}
scan=${SCAN_RESULT:-}
run=${RUN:-}

echo "build-gate: changes=${changes:-<unset>} ignore-expiry=${expiry:-<unset>} build-scan=${scan:-<unset>} run=${run:-<unset>}"

[ "$changes" = success ] || fail "changes job result is '${changes}', not success"
[ "$expiry" = success ] || fail "ignore-expiry result is '${expiry}', not success"

case "$run" in
  true)
    [ "$scan" = success ] || fail "build-scan was required (run=true) but its result is '${scan}'" ;;
  false)
    [ "$scan" = skipped ] || fail "build-scan should have been skipped (run=false) but its result is '${scan}'" ;;
  *)
    fail "changes output run='${run}' is neither true nor false" ;;
esac

echo "build-gate: OK"
