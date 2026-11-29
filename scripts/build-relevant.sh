#!/usr/bin/env bash
# Decide whether a pull request's changed files need the image build-scan matrix.
#
# Usage: scripts/build-relevant.sh WORKFLOW_FILE < changed-files
#   stdin:  one changed path per line (e.g. `git diff --name-only --no-renames`)
#   stdout: `true` (run the matrix) or `false` (skip it)
#   exit:   0 on a decision; 2 on any error (the caller must treat that as failure)
#
# The patterns are read from the workflow's own `on.push.paths`, so the PR skip
# rule and the push trigger cannot drift apart. Only two pattern forms are
# supported: an exact path, and `dir/**` (anything under dir/). Any other glob
# stops the script rather than being guessed at.
#
# Fails toward running: an empty file list prints `true`.
#
# Needs: bash, docker (runs the pinned yq with no network), jq.
set -euo pipefail

# Same pinned yq as scripts/check-ignore-expiry.sh.
YQ_IMAGE="ghcr.io/mikefarah/yq:4.54.2@sha256:5d56494617dce8311106e905aac5c080a2087c905a7f7de2984db2e2cc60ab2e"

die() { echo "build-relevant: $*" >&2; exit 2; }

wf=${1:-}
[ -n "$wf" ] || die "usage: build-relevant.sh WORKFLOW_FILE < changed-files"
[ -f "$wf" ] || die "no such workflow file: $wf"
command -v jq >/dev/null || die "jq is required"
command -v docker >/dev/null || die "docker is required (runs the pinned yq)"

json=$(docker run --rm -i --network none "$YQ_IMAGE" -o json -I 0 '.on.push.paths' <"$wf") \
  || die "yq failed to read on.push.paths from $wf"
printf '%s' "$json" | jq -e 'type == "array" and length > 0 and all(type == "string")' >/dev/null \
  || die "on.push.paths in $wf must be a non-empty list of strings (got: $json)"

exact=()
prefixes=()
while IFS= read -r pat; do
  case "$pat" in
    "" | */ | /*) die "unsupported path pattern: '$pat'" ;;
    */\*\*)
      dir=${pat%/\*\*}
      case "$dir" in *[\*\?\[\]\!]*) die "unsupported path pattern: '$pat'" ;; esac
      prefixes+=("$dir/") ;;
    *[\*\?\[\]\!]*) die "unsupported path pattern: '$pat'" ;;
    *) exact+=("$pat") ;;
  esac
done < <(printf '%s' "$json" | jq -r '.[]')

seen=0
while IFS= read -r f || [ -n "$f" ]; do
  f=${f%$'\r'}
  [ -n "$f" ] || continue
  seen=1
  for e in "${exact[@]+"${exact[@]}"}"; do
    [ "$f" = "$e" ] && { echo true; exit 0; }
  done
  for p in "${prefixes[@]+"${prefixes[@]}"}"; do
    case "$f" in "$p"*) echo true; exit 0 ;; esac
  done
done

if [ "$seen" -eq 0 ]; then echo true; else echo false; fi
