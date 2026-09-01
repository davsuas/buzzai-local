#!/bin/bash
# Security: Clean git history of exposed secrets
# This script uses git filter-repo to remove sensitive data from all commits

set -e

echo "🔒 Starting git history cleanup..."

# Check if git-filter-repo is installed
if ! command -v git filter-repo &> /dev/null; then
    echo "❌ git-filter-repo not found. Installing..."
    pip install git-filter-repo
fi

# Create a backup branch before proceeding
echo "📦 Creating backup branch..."
git branch backup-before-cleanup

# Remove hardcoded npub value from commit messages and diffs
echo "🧹 Removing exposed npub from history..."
git filter-repo \
  --message-callback "lambda x: x.replace(b'npub1…', b'<REDACTED_NPUB>')" \
  --blob-callback "lambda x: x.replace(b'npub1…', b'<REDACTED_NPUB>')"

# Remove hardcoded file paths
echo "🧹 Removing hardcoded file paths from history..."
git filter-repo \
  --message-callback "lambda x: x.replace(b'/path/to/buzzai-local', b'<project-root>')" \
  --blob-callback "lambda x: x.replace(b'/path/to/buzzai-local', b'<project-root>')"

echo "✅ History cleanup complete!"
echo ""
echo "⚠️  Next steps:"
echo "1. Verify the cleanup: git log --oneline"
echo "2. Force push to update remote: git push origin --force-all"
echo "3. If you made a mistake, restore from backup: git reset --hard backup-before-cleanup"
echo ""
echo "📝 To clean up local refs:"
echo "   git reflog expire --expire=now --all && git gc --prune=now"
