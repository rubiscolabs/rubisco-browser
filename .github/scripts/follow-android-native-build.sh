#!/usr/bin/env bash
# Runs a build, showing the output of Gradle's native build (Ladybird and the
# engine) as it goes. Gradle writes it to a file and logs it only once ninja has
# finished, hours later or not at all if the job is cut off.
#
# Usage, from the repository root: follow-android-native-build.sh <command...>
set -euo pipefail

(
  shopt -s nullglob
  while :; do
    logs=(build/ladybird/intermediates/cxx/*/*/logs/*/build_stdout_targets.txt)
    ((${#logs[@]})) && break
    sleep 5
  done
  exec tail -n +1 -F "${logs[0]}"
) &
follower=$!
trap 'kill "${follower}" 2>/dev/null || true' EXIT

"$@"
