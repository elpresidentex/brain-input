#!/bin/bash
# Publishes a release from local master to the public GitHub repo, in the only safe order:
# build + notarize -> verify -> push one squashed commit to public main -> GitHub release -> verify download -> deploy site.
#
#   scripts/publish.sh 0.1.5 "One-line summary for the commit" release-notes.md
#   scripts/publish.sh --pull     # bring commits merged on GitHub (e.g. PRs) into master first
#
# Why: master holds the full private history. The public repo (remote "public") gets one squashed commit per release
# whose tree is exactly master's tree, so private history never leaves this Mac. A pre-push hook installed here
# refuses any other push to the public repo. refs/publish/last remembers the public commit that matches master.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=elpresidentex/brain-input
SITE=https://brain-input.vercel.app
LAST=refs/publish/last
die() { echo "publish: $*" >&2; exit 1; }

# --- one-time setup, repeated harmlessly: remote and push guard ---------------------------------------------
git remote get-url public >/dev/null 2>&1 || git remote add public "https://github.com/$REPO.git"
HOOK="$(git rev-parse --git-common-dir)/hooks/pre-push"
if ! grep -q 'brain-input: publish guard' "$HOOK" 2>/dev/null; then
  [ -e "$HOOK" ] && die "$HOOK exists; merge the guard from scripts/publish.sh by hand"
  cat > "$HOOK" <<'H'
#!/bin/sh
# brain-input: publish guard. master holds private history; only scripts/publish.sh may push to the public repo.
case "$2" in *elpresidentex/brain-input*)
  [ "${PUBLISH_OK:-0}" = 1 ] || { echo "refusing to push to the public repo: use scripts/publish.sh (master holds private history)" >&2; exit 1; };;
esac
H
  chmod +x "$HOOK"
fi

[ "$(git symbolic-ref --short HEAD 2>/dev/null)" = master ] || die "run this on master"
git diff --quiet HEAD -- && git diff --cached --quiet || die "commit or stash your changes first"
git fetch -q public main
PUB=$(git rev-parse public/main)
tree() { git rev-parse "$1^{tree}"; }

# Same tree on both sides means nothing is missing, whatever the history says (e.g. a PR applied by hand).
if [ "$(tree "$PUB")" = "$(tree HEAD)" ]; then git update-ref "$LAST" "$PUB"; fi
git rev-parse -q --verify "$LAST" >/dev/null \
  || die "no $LAST yet and public main differs from master; compare them, then: git update-ref $LAST <public commit matching master>"

if [ "${1:-}" = --pull ]; then
  [ "$PUB" = "$(git rev-parse "$LAST")" ] && { echo "publish: master already has everything on public main"; exit 0; }
  SUBJECTS=$(git log --format='- %s (%h)' "$LAST..$PUB")
  git diff --binary "$LAST" "$PUB" | git apply -3 --index || die "conflicts: resolve them, commit, then run --pull again"
  git commit -q -m "Bring in changes merged on GitHub" -m "$SUBJECTS"
  git update-ref "$LAST" "$PUB"
  git log --oneline -1; exit 0
fi

VERSION=${1:?usage: scripts/publish.sh VERSION "summary" NOTES.md}
SUMMARY=${2:?missing one-line summary}
NOTES=${3:?missing release notes file}
[ -f "$NOTES" ] || die "no notes file $NOTES"
[ "$PUB" = "$(git rev-parse "$LAST")" ] \
  || die "public main has commits master lacks; run scripts/publish.sh --pull first:"$'\n'"$(git log --format='  %h %s' "$LAST..$PUB")"
gh release view "v$VERSION" --repo "$REPO" >/dev/null 2>&1 && die "release v$VERSION already exists"

# --- build, notarize, verify --------------------------------------------------------------------------------
LOG=$(mktemp)
VERSION=$VERSION scripts/release.sh 2>&1 | tee "$LOG"
DMG=build/BrainInput-$VERSION.dmg
grep -qx "notarized: $DMG" "$LOG" || die "the DMG is not notarized; nothing was published"
MIN_OS=$(awk -F= '/^MIN_OS=/{print $2}' scripts/build-app.sh)
PL=build/BrainInput.app/Contents/Info.plist
[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PL")" = "$MIN_OS" ] || die "Info.plist minimum is not $MIN_OS"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PL")" = "$VERSION" ] || die "Info.plist version is not $VERSION"
cmp -s "$DMG" build/BrainInput-latest.dmg || die "BrainInput-latest.dmg is not a copy of $DMG"
SUM=$(shasum -a 256 "$DMG" | cut -d' ' -f1)

# --- push one squashed commit, then the release ---------------------------------------------------------------
C=$(git commit-tree "HEAD^{tree}" -p "$PUB" -m "$VERSION: $SUMMARY")
PUBLISH_OK=1 git push -q public "$C:refs/heads/main"
git update-ref "$LAST" "$C"
gh release create "v$VERSION" "$DMG" build/BrainInput-latest.dmg --repo "$REPO" --target "$C" \
  --title "Brain Input $VERSION (beta)" --notes-file "$NOTES"
GOT=""
for _ in 1 2 3 4 5 6; do
  GOT=$(curl -sfL "https://github.com/$REPO/releases/latest/download/BrainInput-latest.dmg" | shasum -a 256 | cut -d' ' -f1)
  [ "$GOT" = "$SUM" ] && break; sleep 10
done
[ "$GOT" = "$SUM" ] || die "the latest download is not the new DMG yet; the site was NOT deployed. Check the release, then: cd docs && vercel --prod"

# --- only now the site: it links to .../latest/download, which serves the new DMG ------------------------------
( cd docs && { [ -f .vercel/project.json ] || vercel link --yes --project brain-input >/dev/null; } && vercel --prod --yes >/dev/null )
REQ=$(grep -o '<p class="req">[^<]*' docs/index.html | sed 's/.*>//')
curl -sf "$SITE/?v=$(date +%s)" | grep -qF "$REQ" || die "site deployed, but $SITE does not show \"$REQ\" yet"
echo "published $VERSION: commit ${C:0:7} on public main, release v$VERSION, latest download verified, site live ($REQ)"
