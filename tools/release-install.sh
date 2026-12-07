#!/usr/bin/env bash
# Download a GitHub release artifact, verify its checksum and signature,
# and extract it into a destination directory. No git involved: HTTPS only,
# so this also works where SSH (port 22) is blocked or .git is forbidden.
#
# Usage: tools/release-install.sh <version> <dest-parent-dir>
#   Example: tools/release-install.sh 1.0.0 /home/vagrant
#            → downloads baremetal-1.0.0.tar.gz from the GitHub release,
#              verifies it, extracts it to /home/vagrant/baremetal-1.0.0/
set -euo pipefail

REPO_SLUG="${REPO_SLUG:-panchiniak/baremetal}"
PRODUCT="${PRODUCT:-baremetal}"
EXPECTED_KEY="${XWS_RELEASE_KEY:-41CBD5950866AE66}"

VERSION="${1:?Usage: tools/release-install.sh <version> <dest-parent-dir>}"
DEST_PARENT="${2:?Usage: tools/release-install.sh <version> <dest-parent-dir>}"
VERSION="$(printf '%s' "$VERSION" | sed 's/^v//')"

DOWNLOADER=""
if command -v curl >/dev/null 2>&1; then
  DOWNLOADER="curl -fsSL"
elif command -v wget >/dev/null 2>&1; then
  DOWNLOADER="wget -q -O"
else
  echo "error: neither curl nor wget found; cannot download the release"
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

BASE_URL="https://github.com/$REPO_SLUG/releases/download/v$VERSION"
TARBALL="${PRODUCT}-${VERSION}.tar.gz"

for file in "$TARBALL" "$TARBALL.asc" "SHA256SUMS"; do
  if [ "$DOWNLOADER" = "curl -fsSL" ]; then
    curl -fsSL -o "$WORK/$file" "$BASE_URL/$file"
  else
    wget -q -O "$WORK/$file" "$BASE_URL/$file"
  fi
done

# The verifier lives in this checkout; fall back to a self-contained check
# when it is not present (e.g. re-running from inside an extracted release).
if [ -f "$(dirname "$0")/verify-release.sh" ]; then
  EXPECTED_KEY="$EXPECTED_KEY" "$(dirname "$0")/verify-release.sh" \
    "$WORK/$TARBALL" "$WORK/SHA256SUMS" "$WORK/$TARBALL.asc"
else
  KEY_FILE="$(dirname "$0")/tools/keys/release-signing.asc"
  TMP_KEYRING="$(mktemp)"
  trap 'rm -f "$TMP_KEYRING"' EXIT
  ( cd "$WORK" && grep -F "$TARBALL" SHA256SUMS | sha256sum -c - )
  gpg --no-default-keyring --keyring "$TMP_KEYRING" --import "$KEY_FILE" >/dev/null 2>&1
  gpg --no-default-keyring --keyring "$TMP_KEYRING" --status-fd 1 \
      --verify "$WORK/$TARBALL.asc" "$WORK/$TARBALL" 2>/dev/null \
      | grep -q "VALIDSIG .* $EXPECTED_KEY$" \
      || { echo "SIGNATURE FAILED for $TARBALL"; exit 1; }
  echo "VERIFIED: $TARBALL (sha256 ok, GPG signature by $EXPECTED_KEY)"
fi

mkdir -p "$DEST_PARENT"
tar -xzf "$WORK/$TARBALL" -C "$DEST_PARENT"
echo "Extracted to $DEST_PARENT/${PRODUCT}-${VERSION}/"
