#!/usr/bin/env bash
# Purge a literal string from every commit in this repo's history.
#
# Values to scrub are read from a gitignored file, never hardcoded here — a
# cleanup script that embeds the value it removes re-publishes it on every
# clone. Format of .scrub-patterns, one TAB-separated pair per line:
#
#     <literal to remove><TAB><replacement>
#
# Rewriting history does NOT unpublish anything already pushed. Treat any
# value that reached a public remote as disclosed and rotate it.

set -euo pipefail

PATTERNS_FILE="${1:-.scrub-patterns}"
BRANCH="$(git symbolic-ref --short HEAD)"

[[ -f "$PATTERNS_FILE" ]] || { echo "no pattern file: $PATTERNS_FILE" >&2; exit 1; }
[[ -s "$PATTERNS_FILE" ]] || { echo "pattern file is empty: $PATTERNS_FILE" >&2; exit 1; }
git diff --quiet && git diff --cached --quiet || {
  echo "working tree is dirty; commit or stash first" >&2; exit 1; }

# Real backup: a bundle outside the repo. A branch is not a backup — history
# rewriting tools rewrite every ref, that branch included.
BACKUP="../$(basename "$PWD")-pre-scrub-$(date +%Y%m%d%H%M%S).bundle"
git bundle create "$BACKUP" --all >/dev/null
echo "backup bundle: $BACKUP"

if command -v git-filter-repo >/dev/null 2>&1; then
  # filter-repo wants literal==>replacement, and refuses a non-fresh clone.
  sed 's/\t/==>/' "$PATTERNS_FILE" > .git/scrub-replacements
  git filter-repo --force --replace-text .git/scrub-replacements
  rm -f .git/scrub-replacements
  echo "note: filter-repo removed the 'origin' remote; re-add it before pushing."
else
  echo "git-filter-repo not found (brew install git-filter-repo); using filter-branch." >&2
  export PATTERNS_FILE
  FILTER_BRANCH_SQUELCH_WARNING=1 git filter-branch -f --tree-filter '
    while IFS=$'"'"'\t'"'"' read -r lit rep; do
      [ -n "$lit" ] || continue
      files=$(grep -rlF "$lit" . --exclude-dir=.git 2>/dev/null || true)
      [ -n "$files" ] && LIT="$lit" REP="$rep" perl -pi \
        -e "s/\Q$ENV{LIT}\E/$ENV{REP}/g" $files
    done < "$PATTERNS_FILE"
  ' -- "$BRANCH"
fi

echo
echo "verify, then publish:"
echo "  while IFS=\$'\\t' read -r lit _; do git grep -qF \"\$lit\" \$(git rev-list --all) && echo \"STILL PRESENT: \$lit\"; done < $PATTERNS_FILE"
echo "  git push --force-with-lease origin $BRANCH   # --force-with-lease, never bare --force"
echo "  git reflog expire --expire=now --all && git gc --prune=now"
