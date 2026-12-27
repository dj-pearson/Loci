#!/usr/bin/env bash
# Waits until each named workflow has succeeded for a commit pushed to this repository.
#
#   require-green-ci.sh <sha> <workflow-file>...
#
# Needs GH_TOKEN (actions: read) and GITHUB_REPOSITORY. Only push runs count: a
# pull_request run can execute a workflow file that the pull request itself changed.
#
# A commit is usually checked more than once: on develop, then again when master gets it,
# and after a re-run. One successful push run is enough. A run that a newer push cancelled
# does not count against it, so the gate fails only when every run has finished and none
# succeeded.
set -euo pipefail

sha=$1
shift
attempts=${GREEN_CI_ATTEMPTS:-60}
delay=${GREEN_CI_DELAY:-30}

for workflow in "$@"; do
  attempt=1
  while :; do
    # "status/conclusion" of every push run of this workflow for the commit, or "missing".
    states=$(gh api --method GET \
      "repos/$GITHUB_REPOSITORY/actions/workflows/$workflow/runs" \
      -f head_sha="$sha" -f event=push -f per_page=100 \
      --jq '[.workflow_runs[] | "\(.status)/\(.conclusion)"] | if length == 0 then "missing" else join(" ") end')
    pending=0
    failed=""
    passed=0
    for state in $states; do
      case "$state" in
        completed/success) passed=1 ;;
        completed/*) failed="${state#completed/}" ;;
        missing) ;;
        *) pending=1 ;;
      esac
    done
    if [ "$passed" = 1 ]; then
      echo "$workflow succeeded for $sha"
      break
    fi
    if [ "$pending" = 0 ] && [ -n "$failed" ]; then
      echo "::error::$workflow finished as $failed for $sha and has no successful run. Refusing to release it."
      exit 1
    fi
    if [ "$attempt" -ge "$attempts" ]; then
      if [ "$states" = missing ]; then
        echo "::error::$workflow never ran on a push of $sha. CI runs on pushes to master, develop, claude/* and feature/*; push the commit to one of them first."
      else
        echo "::error::$workflow is still '$states' for $sha after $attempts checks."
      fi
      exit 1
    fi
    attempt=$((attempt + 1))
    sleep "$delay"
  done
done
