#!/usr/bin/env bash
# Waits until each named workflow has succeeded for a commit pushed to this repository.
#
#   require-green-ci.sh <sha> <workflow-file>...
#
# Needs GH_TOKEN (actions: read) and GITHUB_REPOSITORY. Only push runs count: a
# pull_request run can execute a workflow file that the pull request itself changed.
set -euo pipefail

sha=$1
shift
attempts=${GREEN_CI_ATTEMPTS:-60}
delay=${GREEN_CI_DELAY:-30}

for workflow in "$@"; do
  attempt=1
  while :; do
    state=$(gh api --method GET \
      "repos/$GITHUB_REPOSITORY/actions/workflows/$workflow/runs" \
      -f head_sha="$sha" -f event=push -f per_page=1 \
      --jq '.workflow_runs[0] | if . == null then "missing" else "\(.status)/\(.conclusion)" end')
    case "$state" in
      completed/success)
        echo "$workflow succeeded for $sha"
        break
        ;;
      completed/*)
        echo "::error::$workflow finished as ${state#completed/} for $sha. Refusing to release it."
        exit 1
        ;;
    esac
    if [ "$attempt" -ge "$attempts" ]; then
      echo "::error::$workflow is still '$state' for $sha after $attempts checks."
      exit 1
    fi
    attempt=$((attempt + 1))
    sleep "$delay"
  done
done
