#!/usr/bin/env bash
# The published feed must keep the existing Accessibility grant. Developer ID builds
# require a separate, planned migration before they may go through release.sh.
TESSERA_RELEASE_LEAF=b43488046b7b4372b6dff39afd2712f6dd665dbd
TESSERA_RELEASE_NAME="Tessera Local Signing"

is_release_identity() {
  [[ "$1" == "$TESSERA_RELEASE_NAME" || "$(printf '%s' "$1" | tr 'A-F' 'a-f')" == "$TESSERA_RELEASE_LEAF" ]]
}

signing_kind() {
  local identity="$1" name="$1"
  if [[ "$identity" == "-" ]]; then echo ad-hoc; return; fi
  if is_release_identity "$identity"; then echo local; return; fi
  if [[ "$identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    name="$(security find-identity -p codesigning | awk -v hash="$identity" '
      toupper($2) == toupper(hash) { split($0, parts, "\""); print parts[2] }
    ')" || return 1
    if [[ -z "$name" ]]; then echo "Cannot resolve signing identity $identity" >&2; return 1; fi
  fi
  if [[ "$name" == "Developer ID Application:"* ]]; then echo developer-id
  else echo local
  fi
}
