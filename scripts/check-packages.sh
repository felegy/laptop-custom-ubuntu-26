#!/bin/bash
# Quick check that every listed package name has an install candidate.
set -euo pipefail
ENGINE="${ENGINE:-docker}"
BASE_IMAGE="${BASE_IMAGE:-ubuntu:26.04}"
cd "$(dirname "$0")/.."
"$ENGINE" run --rm -v "$PWD/packages:/p:ro" "$BASE_IMAGE" bash -c '
  apt-get update -qq >/dev/null
  rc=0
  for pkg in $(grep -hvE "^\s*(#|$)" /p/*.list); do
    cand="$(apt-cache policy "$pkg" | awk "/Candidate:/ {print \$2}")"
    if [ -z "$cand" ] || [ "$cand" = "(none)" ]; then echo "MISSING: $pkg"; rc=1; fi
  done
  [ $rc -eq 0 ] && echo "all package names resolve"
  exit $rc
'
