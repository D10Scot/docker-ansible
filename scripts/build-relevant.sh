#!/usr/bin/env bash
# Decide whether a pull request's changed files need the image build-scan matrix.
#
# Usage: scripts/build-relevant.sh WORKFLOW_FILE [WORKFLOW_FILE...] < changed-files
#   stdin:  changed paths, NUL-separated, as from `git diff -z --name-only`.
#           NUL input is required: without -z, git C-quotes unusual names
#           ("images/caf\303\251"), which would match no pattern and fail open.
#   stdout: `true` (run the matrix) or `false` (skip it)
#   exit:   0 on a decision; 2 on any error (the caller must treat that as failure)
#
# The patterns are the union of `on.push.paths` from every WORKFLOW_FILE. The
# workflow passes both the base branch's and the PR's build.yml, so a PR cannot
# narrow the list it is judged against by editing it. Only two pattern forms are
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

[ "$#" -ge 1 ] || die "usage: build-relevant.sh WORKFLOW_FILE [WORKFLOW_FILE...] < changed-files"
command -v jq >/dev/null || die "jq is required"
command -v docker >/dev/null || die "docker is required (runs the pinned yq)"

exact=()
prefixes=()
for wf in "$@"; do
  [ -f "$wf" ] || die "no such workflow file: $wf"
  json=$(docker run --rm -i --network none "$YQ_IMAGE" -o json -I 0 '.on.push.paths' <"$wf") \
    || die "yq failed to read on.push.paths from $wf"
  printf '%s' "$json" | jq -e 'type == "array" and length > 0 and all(type == "string")' >/dev/null \
    || die "on.push.paths in $wf must be a non-empty list of strings (got: $json)"
  while IFS= read -r pat; do
    case "$pat" in
      "" | */ | /*) die "unsupported path pattern: '$pat'" ;;
      */\*\*)
        dir=${pat%/\*\*}
        case "$dir" in *[\*\?\[\]\!+]*) die "unsupported path pattern: '$pat'" ;; esac
        prefixes+=("$dir/") ;;
      *[\*\?\[\]\!+]*) die "unsupported path pattern: '$pat'" ;;
      *) exact+=("$pat") ;;
    esac
  done < <(printf '%s' "$json" | jq -r '.[]')
done

matches() {
  local c=$1 e p
  for e in "${exact[@]+"${exact[@]}"}"; do [ "$c" = "$e" ] && return 0; done
  for p in "${prefixes[@]+"${prefixes[@]}"}"; do case "$c" in "$p"*) return 0 ;; esac; done
  return 1
}

seen=0
while IFS= read -r -d '' f || [ -n "$f" ]; do
  [ -n "$f" ] || continue
  seen=1
  matches "$f" && { echo true; exit 0; }
  # A record with a newline is either a real name containing one, or input that was
  # newline-separated by mistake. Also try each line, so the mistake fails toward
  # running rather than open (a false match only runs the matrix).
  case "$f" in
    *$'\n'*)
      while IFS= read -r line; do
        [ -n "$line" ] && matches "$line" && { echo true; exit 0; }
      done <<<"$f" ;;
  esac
done

if [ "$seen" -eq 0 ]; then echo true; else echo false; fi
