#!/usr/bin/env bash
# Verify a release tarball: SHA256 checksum, then GPG signature whose key
# must match the pinned signing key. The public key bundled at
# tools/keys/release-signing.asc is used when present, so verification does
# not depend on the local keyring.
#
# Usage: tools/verify-release.sh <product-version.tar.gz> [SHA256SUMS] [signature]
set -euo pipefail

EXPECTED_KEY="${XWS_RELEASE_KEY:-41CBD5950866AE66}"

TARBALL="${1:?Usage: tools/verify-release.sh <product-version.tar.gz> [SHA256SUMS] [signature]}"
BASE="$(basename "$TARBALL")"
DIR="$(cd "$(dirname "$TARBALL")" && pwd)"
SHA_FILE="${2:-$DIR/SHA256SUMS}"
SIG_FILE="${3:-$TARBALL.asc}"
# Resolve relative companion paths against the original cwd before cd-ing.
case "$TARBALL" in /*) ;; *) TARBALL="$(pwd)/$TARBALL" ;; esac
case "$SHA_FILE" in /*) ;; *) SHA_FILE="$(pwd)/$SHA_FILE" ;; esac
case "$SIG_FILE" in /*) ;; *) SIG_FILE="$(pwd)/$SIG_FILE" ;; esac
[ -f "$SHA_FILE" ] || { echo "FAILED: checksums file not found: $SHA_FILE"; exit 1; }
[ -f "$SIG_FILE" ] || { echo "FAILED: signature not found: $SIG_FILE"; exit 1; }

( cd "$DIR" && grep -F "$BASE" "$SHA_FILE" | sha256sum -c - ) || {
  echo "CHECKSUM FAILED for $BASE"
  exit 1
}

# GOODSIG is only emitted when the signature is cryptographically valid;
# its second token is the primary key id.
verify_sig() {
  local keyring="$1" out rc=1
  out="$(mktemp)"
  if [ -n "$keyring" ] && [ "$keyring" != "-" ]; then
    gpg --no-default-keyring --keyring "$keyring" --status-fd 1 \
        --verify "$SIG_FILE" "$TARBALL" >"$out" 2>/dev/null
  else
    gpg --status-fd 1 --verify "$SIG_FILE" "$TARBALL" >"$out" 2>/dev/null
  fi
  grep -q "GOODSIG $EXPECTED_KEY " "$out" && rc=0
  rm -f "$out"
  return "$rc"
}

KEY_FILE="$(cd "$(dirname "$0")/.." && pwd)/tools/keys/release-signing.asc"
ok=0
if [ -f "$KEY_FILE" ]; then
  tmp_keyring="$(mktemp)"
  trap 'rm -f "$tmp_keyring"' EXIT
  if gpg --no-default-keyring --keyring "$tmp_keyring" --import "$KEY_FILE" >/dev/null 2>&1 \
     && verify_sig "$tmp_keyring"; then
    ok=1
  fi
else
  if verify_sig "-"; then
    ok=1
  fi
fi

[ "$ok" = 1 ] || { echo "SIGNATURE FAILED for $BASE (expected key $EXPECTED_KEY)"; exit 1; }
echo "VERIFIED: $BASE (sha256 ok, GPG signature by $EXPECTED_KEY)"
