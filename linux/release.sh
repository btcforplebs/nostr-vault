#!/bin/sh
# Publishes a Linux release on GitHub, never marked Latest. The Android release must stay Latest: Obtainium and
# links like releases/latest take the Latest release's files, and a Linux release's Alpine .apk packages were picked
# up as the Android app when v3.3.3-linux took Latest (2026-12-07).
#
#   linux/release.sh draft <tag> <full commit sha> <files dir> <notes file> [--prerelease]
#   linux/release.sh publish <tag>
#
# draft makes a draft release with every file in <files dir>; check it, then publish. publish then checks that the
# repo's Latest release is still an Android one (vX.Y.Z-bN) and fails if not. GH_REPO overrides the repo.
set -eu
REPO=${GH_REPO:-btcforplebs/nostr-vault}

die() { echo "release.sh: $*" >&2; exit 1; }

linux_tag() {
  # vX.Y.Z-linux, vX.Y.Z-linux-beta.N, or a bare vX.Y.Z (v3.3.0). Never an Android tag (vX.Y.Z-bN).
  printf '%s\n' "$1" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-linux(-beta\.[0-9]+)?)?$' || die "$1 is not a Linux release tag"
}

case "${1:-}" in
  draft)
    [ $# -ge 5 ] || die "usage: draft <tag> <full commit sha> <files dir> <notes file> [--prerelease]"
    tag=$2 sha=$3 dir=$4 notes=$5 pre=${6:-}
    linux_tag "$tag"
    printf '%s\n' "$sha" | grep -Eq '^[0-9a-f]{40}$' || die "give the full 40-character commit sha, not $sha"
    [ -d "$dir" ] || die "no files dir $dir"
    [ -f "$notes" ] || die "no notes file $notes"
    [ -z "$pre" ] || [ "$pre" = --prerelease ] || die "unknown option $pre"
    # shellcheck disable=SC2086 # $pre is empty or one word
    gh release create "$tag" "$dir"/* -R "$REPO" --draft --latest=false --target "$sha" --title "$tag" --notes-file "$notes" $pre
    ;;
  publish)
    [ $# -eq 2 ] || die "usage: publish <tag>"
    linux_tag "$2"
    gh release edit "$2" -R "$REPO" --draft=false --latest=false
    latest=$(gh api "repos/$REPO/releases/latest" -q .tag_name)
    printf '%s\n' "$latest" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+-b[0-9]+$' \
      || die "Latest is $latest, not an Android release: mark the newest Android release Latest again (gh release edit <vX.Y.Z-bN> -R $REPO --latest)"
    echo "published $2 (not Latest; Latest is still $latest)"
    ;;
  *) die "usage: draft <tag> <full commit sha> <files dir> <notes file> [--prerelease] | publish <tag>" ;;
esac
