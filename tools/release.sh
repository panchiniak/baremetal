#!/usr/bin/env bash
# Build a signed release: signed tag + source tarball + SHA256SUMS + GPG signature.
#
# The tarball is produced with `git archive` from the signed tag, so its
# provenance is an exact commit (also embedded in the VERSION file inside
# the archive via export-subst). Nothing is built or signed by a third
# party: GitHub only hosts the resulting files.
#
# Usage: tools/release.sh <version> [--allow-dirty]
set -euo pipefail

REPO_SLUG="${REPO_SLUG:-panchiniak/baremetal}"
PRODUCT="${PRODUCT:-baremetal}"
BRANCH="${RELEASE_BRANCH:-master}"
SIGNING_KEY="${SIGNING_KEY:-41CBD5950866AE66}"

VERSION="${1:-}"
[ -n "$VERSION" ] || { echo "Usage: tools/release.sh <version> [--allow-dirty]"; exit 1; }
VERSION="$(printf '%s' "$VERSION" | sed 's/^v//')"
case "$VERSION" in
  *[!0-9.]*) echo "Invalid version: $VERSION"; exit 1 ;;
esac

ALLOW_DIRTY=false
[ "${2:-}" = "--allow-dirty" ] && ALLOW_DIRTY=true

cd "$(dirname "$0")/.."

branch="$(git branch --show-current)"
[ "$branch" = "$BRANCH" ] || { echo "error: run from branch '$BRANCH' (current: $branch)"; exit 1; }
if [ "$ALLOW_DIRTY" = false ]; then
  [ -z "$(git status --porcelain --untracked-files=no)" ] || {
    echo "error: working tree has uncommitted changes (--allow-dirty to override;"
    echo "       note git archive only includes committed content either way)"
    exit 1
  }
fi
git fetch origin "$BRANCH" >/dev/null 2>&1 || true
[ "$(git rev-parse HEAD)" = "$(git rev-parse "origin/$BRANCH")" ] || {
  echo "error: local $BRANCH is not in sync with origin/$BRANCH; push or pull first"
  exit 1
}

gpg --list-secret-keys "$SIGNING_KEY" >/dev/null 2>&1 || {
  echo "error: signing key $SIGNING_KEY is not available in the GPG keyring"
  exit 1
}

git tag -s "v$VERSION" -m "$PRODUCT v$VERSION"
tag_commit="$(git rev-parse "v$VERSION^{commit}")"
echo "Signed tag v$VERSION -> $tag_commit"

out_dir="release"
mkdir -p "$out_dir"
tarball="$out_dir/${PRODUCT}-${VERSION}.tar.gz"
git archive --format=tar.gz --prefix="${PRODUCT}-${VERSION}/" "v$VERSION" -o "$tarball"
( cd "$out_dir" && sha256sum "${PRODUCT}-${VERSION}.tar.gz" > SHA256SUMS )
# No --batch here: batch mode disables pinentry entirely, which breaks
# interactive signing on machines where the agent has no cached passphrase
# (e.g. an SSH session into the VM: pinentry-curses needs the prompt).
gpg --yes --detach-sign --local-user "$SIGNING_KEY" -o "${tarball}.asc" "$tarball"

cat <<EOF

Release v$VERSION built:
  $tarball          ($(du -h "$tarball" | cut -f1))
  ${tarball}.asc      (GPG signature, key $SIGNING_KEY)
  $out_dir/SHA256SUMS
  commit: $tag_commit   (embedded in the tarball's VERSION file)

Publish on GitHub (install https://cli.github.com, then 'gh auth login'):

  gh release create v$VERSION \\
    "$tarball" "${tarball}.asc" "$out_dir/SHA256SUMS" \\
    --repo $REPO_SLUG --title "$PRODUCT v$VERSION" --notes "See CHANGELOG.md"

Or open https://github.com/$REPO_SLUG/releases/new?tag=v$VERSION and
attach the three files manually.
EOF
