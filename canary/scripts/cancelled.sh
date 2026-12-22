#!/usr/bin/env bash
# cancelled.sh — decide what a cancelled or abandoned `upstream-result` means.
#
# GitHub drops a job that no runner picked up in time, which says nothing about
# Bynk. `needs.<job>.result` calls that `abandoned`; the API calls it
# `cancelled`. It also cancels a job that ran past its time limit, which may
# well be a Bynk release that hangs. This tells the two apart from the run's jobs,
# and prints one word:
#
#   inconclusive   every cancelled job never started, and no job failed
#   fail           anything else, including a run whose jobs can't be read
#
# Environment:
#   REPO     owner/name of the repository under test (required)
#   RUN_ID   the workflow run (required)
#   GH       the `gh` command to call (default: gh); tests point it at a fake
set -euo pipefail

GH="${GH:-gh}"
: "${REPO:?}" "${RUN_ID:?}"

if ! jobs="$("$GH" api "repos/${REPO}/actions/runs/${RUN_ID}/jobs?per_page=100")"; then
  echo "::warning::could not read this run's jobs, so the cancelled checks count as a failure" >&2
  echo fail
  exit 0
fi

jq -r '
  [.jobs[] | select(.conclusion == "cancelled")] as $cancelled
  | if ($cancelled | length) > 0
      and all($cancelled[]; (.runner_id // 0) == 0 and ((.steps // []) | length) == 0)
      and all(.jobs[]; .conclusion != "failure" and .conclusion != "timed_out")
    then "inconclusive" else "fail" end
' <<<"$jobs"
