#!/usr/bin/env bash
# Installs apt packages on a GitHub-hosted Ubuntu runner and survives a slow
# mirror.
#
# Why: on 2026-11-20 the release's Linux job spent 29 minutes in a plain
# `apt-get install` (206 MB at 122 kB/s from azure.archive.ubuntu.com, the same
# step takes about a minute on a normal runner) and the release never finished.
# On 2026-12-30 the same mirror took 10.5 minutes: two 240s download timeouts,
# then archive.ubuntu.com loaded the same data in 43s.
#
# What it does:
#   1. Probes the configured mirror and two fallbacks with a small Release file
#      and switches to the fastest reachable one before downloading anything.
#   2. Downloads the packages first (`--download-only`) under a time limit.
#      Killing apt there is safe: nothing is installed yet and the partial
#      files are kept, so the next attempt resumes.
#   3. On a slow attempt it retries with the next mirror (after the first
#      timeout, not after two), then installs from the downloaded files (a few
#      seconds, no time limit: it is never interrupted mid-install).
#
# Usage: scripts/ci-apt-install.sh package...
# Tuning (environment): APT_ATTEMPT_SECONDS (default 180), APT_PROBE_SECONDS
# (default 6), APT_SUDO (default "sudo"), APT_GET (default "apt-get"),
# APT_SOURCES (the file naming the mirror, default
# /etc/apt/sources.list.d/ubuntu.sources).
set -euo pipefail

sudo_cmd="${APT_SUDO-sudo}"
apt="${APT_GET:-apt-get}"
limit="${APT_ATTEMPT_SECONDS:-180}"
probe_limit="${APT_PROBE_SECONDS:-6}"
sources="${APT_SOURCES:-/etc/apt/sources.list.d/ubuntu.sources}"
# Mirrors tried when the configured one is missing or slow.
fallbacks=("http://archive.ubuntu.com/ubuntu/" "https://mirrors.edge.kernel.org/ubuntu/")

if [ "$#" -eq 0 ]; then
  echo "usage: $0 package..." >&2
  exit 2
fi

run() { ${sudo_cmd:+$sudo_cmd} "$@"; }
opts=(-o Acquire::Retries=2 -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30)

mirror_uri() {
  if [ -f "$sources" ]; then
    sed -n -E 's/^URIs:[[:space:]]*([^[:space:]]+).*/\1/p' "$sources" | head -n 1
  fi
}

suite_name() {
  local suite=""
  if [ -f "$sources" ]; then
    suite="$(sed -n -E 's/^Suites:[[:space:]]*([^[:space:]]+).*/\1/p' "$sources" | head -n 1)"
  fi
  echo "${suite:-noble}"
}

use_mirror() {
  local uri="$1"
  if [ -f "$sources" ] && grep -qE '^URIs:' "$sources"; then
    echo "apt: switching to $uri"
    run sed -i -E "s#^URIs:.*#URIs: $uri#" "$sources"
    run "$apt" "${opts[@]}" update
  else
    echo "apt: no $sources to switch mirrors in; trying the same one again"
  fi
}

# Pick the fastest reachable mirror from the configured URI and the fallbacks.
current="$(mirror_uri || true)"
suite="$(suite_name)"
best="$current"
best_time=""
if command -v curl >/dev/null 2>&1; then
  for uri in "$current" "${fallbacks[@]}"; do
    [ -n "$uri" ] || continue
    probe="${uri%/}/dists/${suite}/Release"
    if ! t="$(curl -fsS --max-time "$probe_limit" -o /dev/null -w '%{time_total}' "$probe" 2>/dev/null)"; then
      continue
    fi
    [ -n "$t" ] || continue
    echo "apt: probe ${uri} (${t}s)"
    if [ -z "$best_time" ] || awk -v a="$t" -v b="$best_time" 'BEGIN { exit !(a < b) }'; then
      best="$uri"
      best_time="$t"
    fi
  done
fi

if [ -n "$best" ] && [ "$best" != "$current" ]; then
  use_mirror "$best"
else
  run "$apt" "${opts[@]}" update
fi

# Mirrors still to try if downloads stall, skipping whichever is in use now.
remaining=()
for uri in "${fallbacks[@]}"; do
  [ "$uri" = "$best" ] || remaining+=("$uri")
done

attempt=1
max=3
until run timeout "$limit" "$apt" "${opts[@]}" install -y --download-only "$@"; do
  status=$?
  if [ "$attempt" -ge "$max" ]; then
    echo "apt: the download failed $attempt times (last status $status); giving up" >&2
    exit 1
  fi
  echo "apt: attempt $attempt did not finish in ${limit}s (status $status)"
  idx=$((attempt - 1))
  if [ "$idx" -lt "${#remaining[@]}" ]; then
    use_mirror "${remaining[$idx]}"
  fi
  attempt=$((attempt + 1))
done

run "$apt" "${opts[@]}" install -y "$@"
