#!/bin/bash
# Publish a Deep End release. Installed copies find it within a few hours and
# update themselves (see Sources/DeepWorkTimer/Updater.swift).
#   ./release.sh 0.2.0     start the Release workflow on GitHub and wait for it
#   ./release.sh --setup   once: store a signing key as a GitHub secret, its public half in Info.plist
#
# The build runs on GitHub (.github/workflows/release.yml), which signs the zip
# with the DEEPEND_SIGNING_KEY secret. Nothing secret is kept on this Mac.
set -euo pipefail
cd "$(dirname "$0")"

SECRET="DEEPEND_SIGNING_KEY"
PLIST="Resources/Info.plist"
SIGNER=".build/release/DeepEndRelease"
# Where the key lived before it moved to GitHub; --setup reuses it so installed copies keep updating.
OLD_KEYCHAIN_ITEM="Deep End update signing"

need_gh() {
  command -v gh >/dev/null || { echo "Needs the GitHub CLI: brew install gh" >&2; exit 1; }
  gh auth status >/dev/null 2>&1 || { echo "Sign in to GitHub first: gh auth login" >&2; exit 1; }
}

valid_version() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Usage: ./release.sh <version>   e.g. ./release.sh 0.2.0" >&2; exit 1; }
}

# --- Once: make the key and hand it to GitHub --------------------------------
if [[ "${1:-}" == "--setup" ]]; then
  need_gh
  swift build -c release --product DeepEndRelease >/dev/null
  if KEY=$(security find-generic-password -s "$OLD_KEYCHAIN_ITEM" -a "$USER" -w 2>/dev/null); then
    echo "Using the signing key already in your keychain, so installed copies keep updating."
  else
    KEY=$("$SIGNER" keygen)
  fi
  printf '%s' "$KEY" | gh secret set "$SECRET"
  PUBLIC=$(printf '%s' "$KEY" | "$SIGNER" public-key)
  unset KEY
  /usr/libexec/PlistBuddy -c "Set :DEUpdatePublicKey $PUBLIC" "$PLIST" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :DEUpdatePublicKey string $PUBLIC" "$PLIST"
  echo "Stored the signing key as the $SECRET secret on GitHub. Public key in $PLIST: $PUBLIC"
  exit 0
fi

# --- On GitHub: build, sign, tag and publish ---------------------------------
if [[ "${1:-}" == "--publish" ]]; then
  VERSION="${2:-}"; valid_version "$VERSION"; TAG="v$VERSION"
  [[ -n "${DEEPEND_SIGNING_KEY:-}" ]] || { echo "The $SECRET secret is missing. Run ./release.sh --setup." >&2; exit 1; }
  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && { echo "$TAG already exists." >&2; exit 1; }
  CURRENT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
  if [[ "$(printf '%s\n%s\n' "$CURRENT" "$VERSION" | sort -V | tail -1)" != "$VERSION" || "$CURRENT" == "$VERSION" ]]; then
    echo "$VERSION isn't newer than the current $CURRENT." >&2
    exit 1
  fi

  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(( $(git rev-list --count HEAD) + 1 ))" "$PLIST"
  swift build -c release --product DeepEndRelease >/dev/null
  ./build.sh --no-install

  # One zip holding both apps; the updater replaces the Focus helper only if it changed.
  STAGE=$(mktemp -d)
  ditto "build/Deep End.app" "$STAGE/Deep End.app"
  ditto "build/Deep Work Focus.app" "$STAGE/Deep Work Focus.app"
  ZIP="build/DeepEnd-$VERSION.zip"
  rm -f "$ZIP" "$ZIP.sig"
  ditto -c -k --sequesterRsrc "$STAGE" "$ZIP"
  rm -rf "$STAGE"
  printf '%s' "$DEEPEND_SIGNING_KEY" | "$SIGNER" sign "$ZIP" > "$ZIP.sig"

  # Someone may have pushed while this built: put the bump on top of their work,
  # and push the branch and tag together so a rejected push leaves no stray tag.
  BRANCH=${GITHUB_REF_NAME:-$(git branch --show-current)}
  git commit -q -m "Release $TAG" -- "$PLIST"
  git pull -q --rebase origin "$BRANCH"
  git tag -a "$TAG" -m "Deep End $VERSION"
  git push -q --atomic origin "HEAD:refs/heads/$BRANCH" "$TAG"
  gh release create "$TAG" "$ZIP" "$ZIP.sig" --title "Deep End $VERSION" --generate-notes --verify-tag
  echo "Published $TAG."
  exit 0
fi

# --- On your Mac: start the workflow -----------------------------------------
VERSION="${1:-}"; valid_version "$VERSION"
need_gh
gh secret list | grep -q "^$SECRET[[:space:]]" || { echo "No signing key on GitHub yet. Run ./release.sh --setup first." >&2; exit 1; }
BRANCH=$(git branch --show-current)
if [[ "$BRANCH" != "main" ]]; then
  read -r -p "You're on $BRANCH, not main. Release from it anyway? [y/N] " answer
  [[ "$answer" == [yY] ]] || exit 1
fi
git fetch -q origin "$BRANCH"
if [[ "$(git rev-parse HEAD)" != "$(git rev-parse "origin/$BRANCH")" ]]; then
  echo "Note: GitHub builds origin/$BRANCH, which isn't the same as your local $BRANCH. Push first if you meant to include your latest commits." >&2
  read -r -p "Carry on? [y/N] " answer
  [[ "$answer" == [yY] ]] || exit 1
fi

gh workflow run release.yml --ref "$BRANCH" -f version="$VERSION"
echo "Started the Release workflow for $VERSION on GitHub."
sleep 5
RUN=$(gh run list --workflow release.yml --branch "$BRANCH" --limit 1 --json databaseId -q '.[0].databaseId')
gh run watch "$RUN" --exit-status
git pull -q --ff-only origin "$BRANCH" || true  # the version bump GitHub committed
echo "Published v$VERSION. Installed copies will update within a few hours."
