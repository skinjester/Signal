#!/usr/bin/env bash
# Test, build, package and publish SIGNAL as a GitHub release.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat <<'EOF'
Usage: bash scripts/release.sh [version] [options]

Tests and builds SIGNAL, zips the app, pushes the current branch and
publishes the zip as a GitHub release.

  version          Release this version. Updates and commits VERSION if it differs.
                   Defaults to the version in VERSION.
  --prerelease     Mark the release as a pre-release.
  --draft          Create the release as a draft for review on GitHub.
  --notes TEXT     Use TEXT as the release notes. Defaults to generated notes.
  --dry-run        Test, build and package without committing, pushing or publishing.
  -h, --help       Show this help.
EOF
}

die() { echo "release: $*" >&2; exit 1; }

requested=""
dry_run=0
notes=""
flags=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --prerelease) flags+=(--prerelease) ;;
    --draft) flags+=(--draft) ;;
    --dry-run) dry_run=1 ;;
    --notes) [[ $# -ge 2 ]] || die "--notes needs text."; notes="$2"; shift ;;
    -*) die "Unknown option: $1" ;;
    *) [[ -z "$requested" ]] || die "Only one version can be given."; requested="${1#v}" ;;
  esac
  shift
done

command -v gh >/dev/null || die "Install the GitHub CLI: brew install gh"
gh auth status >/dev/null 2>&1 || die "Sign in to GitHub: gh auth login"

current="$(tr -d '[:space:]' < VERSION)"
version="${requested:-$current}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid version: $version"
tag="v$version"

branch="$(git symbolic-ref --quiet --short HEAD)" || die "Check out a branch before releasing."
remote="$(git remote get-url origin 2>/dev/null)" || die "No origin remote is configured."
repo="$(gh repo view "$remote" --json nameWithOwner --jq .nameWithOwner)"

git fetch --quiet origin "$branch" || die "Could not fetch origin/$branch."
git merge-base --is-ancestor FETCH_HEAD HEAD || die "$branch is behind origin/$branch. Pull first."

if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
  die "Release $tag already exists. Choose a new version."
fi
if [[ -n "$(git ls-remote --tags origin "refs/tags/$tag")" ]]; then
  die "Tag $tag already exists on origin. Choose a new version."
fi

if [[ -n "$(git status --porcelain)" ]]; then
  if [[ $dry_run -eq 1 ]]; then
    echo "release: warning: there are uncommitted changes. A real release would stop here." >&2
  else
    git status --short >&2
    die "Commit or stash these changes before releasing."
  fi
fi

bash scripts/test.sh

restore_version=0
stage=""
cleanup() {
  if [[ $restore_version -eq 1 ]]; then printf '%s\n' "$current" > VERSION; fi
  if [[ -n "$stage" ]]; then rm -rf "$stage"; fi
}
trap cleanup EXIT
if [[ "$version" != "$current" ]]; then
  restore_version=1
  printf '%s\n' "$version" > VERSION
fi

bash scripts/build.sh

arch="$(uname -m)"
printf -v serial '%03d' "$((10#$(cat "build/counters/macos-${arch}.txt")))"
name="SIGNAL-${version}-b${serial}"
dist="$PWD/build/dist/macos/$name"
app="$dist/$name.app"
[[ -d "$app" ]] || die "Expected build output at $app"

zip="$dist/SIGNAL-${version}-macos-${arch}.zip"
stage="$(mktemp -d "$PWD/build/release.XXXXXX")"
ditto "$app" "$stage/SIGNAL.app"
codesign --verify --strict "$stage/SIGNAL.app"
if codesign -dvv "$stage/SIGNAL.app" 2>&1 | grep -q '^Authority=Developer ID Application:'; then
  profile="${SIGNAL_NOTARY_PROFILE:-SIGNAL}"
  if [[ $dry_run -eq 1 ]]; then
    echo "Dry run: skipping notarization."
  else
    xcrun --find notarytool >/dev/null 2>&1 || die "Notarization needs Xcode's notarytool."
    ditto -c -k --norsrc --noextattr --keepParent "$stage/SIGNAL.app" "$stage/notarize.zip"
    echo "Submitting to Apple for notarization..."
    result="$(xcrun notarytool submit "$stage/notarize.zip" --keychain-profile "$profile" --wait --output-format plist)" \
      || die "Could not submit for notarization. Check the keychain profile '$profile' (xcrun notarytool store-credentials $profile)."
    status="$(printf '%s' "$result" | plutil -extract status raw -o - -)"
    if [[ "$status" != "Accepted" ]]; then
      submission="$(printf '%s' "$result" | plutil -extract id raw -o - -)"
      xcrun notarytool log "$submission" --keychain-profile "$profile" >&2 || true
      die "Notarization ended with status $status."
    fi
    xcrun stapler staple "$stage/SIGNAL.app"
    xcrun stapler validate "$stage/SIGNAL.app"
    spctl --assess --type execute "$stage/SIGNAL.app"
    rm "$stage/notarize.zip"
  fi
fi
ditto -c -k --norsrc --noextattr --keepParent "$stage/SIGNAL.app" "$zip"
echo "Packaged $zip"

if [[ $dry_run -eq 1 ]]; then
  echo "Dry run complete. $tag was not published."
  exit 0
fi

if [[ $restore_version -eq 1 ]]; then
  git commit --quiet -m "Bump app version to $version" -- VERSION
  restore_version=0
fi

git push origin "HEAD:refs/heads/$branch"
sha="$(git rev-parse HEAD)"

args=(release create "$tag" "$zip" --repo "$repo" --target "$sha" --title "SIGNAL $version")
if [[ -n "$notes" ]]; then
  args+=(--notes "$notes")
else
  args+=(--generate-notes)
fi
gh "${args[@]}" ${flags[@]+"${flags[@]}"}
