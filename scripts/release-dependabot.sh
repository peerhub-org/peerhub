#!/usr/bin/env bash
# Prepares Dependabot PRs as releases: merges main, bumps the patch version in
# VERSION and README.md, adds the CHANGELOG.md entry and schedules a "vX.Y.Z" squash.
#
# With PR set: handles only that PR; AUTO_MERGE=true enables auto-merge.
# Without PR: main has moved, so refreshes every open PR and keeps auto-merge where it was on.
set -euo pipefail

FILES=(VERSION README.md CHANGELOG.md)

prepare() {
  local pr=$1 auto=$2 branch title had_auto current new
  branch=$(gh pr view "$pr" --json headRefName --jq .headRefName)
  title=$(gh pr view "$pr" --json title --jq .title)
  had_auto=$(gh pr view "$pr" --json autoMergeRequest --jq '.autoMergeRequest != null')

  git fetch -q origin main "$branch"
  git checkout -q --detach "origin/$branch"

  current=$(git show origin/main:VERSION)
  if [[ ! $current =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    echo "Invalid VERSION on main: $current" >&2
    return 1
  fi
  new="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.$((BASH_REMATCH[3] + 1))"

  if git merge-base --is-ancestor origin/main HEAD && [[ $(cat VERSION) == "$new" ]]; then
    echo "#$pr is already at v$new"
  else
    git merge -q --no-ff --no-commit origin/main || true
    # The version is always recalculated from main.
    git checkout -q origin/main -- "${FILES[@]}"
    if [[ -n $(git diff --name-only --diff-filter=U) ]]; then
      git merge --abort
      echo "::warning::#$pr conflicts with main; Dependabot should rebase it"
      return 0
    fi

    echo "$new" > VERSION
    sed -i "s|badge/version-$current-|badge/version-$new-|" README.md
    awk -v v="$new" -v d="$(date -u +%F)" '
      !done && /^## \[/ {
        printf "## [%s] - %s\n\n### Added\n\n### Changed\n\n### Fixed\n- Dependabot security update\n\n", v, d
        done = 1
      }
      { print }
    ' CHANGELOG.md > "${RUNNER_TEMP:-/tmp}/changelog"
    cat "${RUNNER_TEMP:-/tmp}/changelog" > CHANGELOG.md

    if ! grep -q "badge/version-$new-" README.md || ! grep -qF "## [$new]" CHANGELOG.md; then
      echo "Could not update README.md or CHANGELOG.md" >&2
      return 1
    fi

    git add "${FILES[@]}"
    # [dependabot skip] lets Dependabot rebase over this commit.
    git commit -q -m "chore: release v$new [dependabot skip]"
    git push -q origin "HEAD:refs/heads/$branch"
    echo "#$pr -> v$new"
  fi

  if [[ $auto == true || $had_auto == true ]]; then
    # Re-enable it so the squash title carries the new version.
    if [[ $had_auto == true ]]; then gh pr merge "$pr" --disable-auto; fi
    gh pr merge "$pr" --auto --squash --subject "v$new" --body "* $title"
  fi
}

if [[ -n ${PR:-} ]]; then
  prepare "$PR" "${AUTO_MERGE:-false}"
else
  prs=$(gh pr list --base main --state open --app dependabot --json number --jq '.[].number')
  for pr in $prs; do prepare "$pr" false; done
fi
