#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: $0 <input.ipa> <new.bundle.id>"
  echo "Example: $0 CardFace-1.2.6-build9-unsigned.ipa com.yourteam.cardface"
}

if [[ $# -ne 2 ]]; then
  usage
  exit 1
fi

INPUT="$1"
BUNDLE_ID="$2"

[[ -f "$INPUT" ]] || { echo "IPA not found: $INPUT"; exit 1; }
[[ "$BUNDLE_ID" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || {
  echo "Invalid bundle id: $BUNDLE_ID"
  exit 1
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

unzip -q "$INPUT" -d "$WORK"
APP="$(find "$WORK/Payload" -maxdepth 1 -name '*.app' -type d | head -1)"
[[ -n "$APP" ]] || { echo "No .app found under Payload/"; exit 1; }

plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Info.plist"

# Strip any existing signature/profile so the next signing tool starts clean.
rm -rf "$APP/_CodeSignature" "$APP/embedded.mobileprovision"
find "$APP" -maxdepth 2 -type f -perm -111 -print0 2>/dev/null \
  | while IFS= read -r -d '' bin; do
      codesign --remove-signature "$bin" >/dev/null 2>&1 || true
    done

OUT_DIR="$(cd "$(dirname "$INPUT")" && pwd)"
OUT="$OUT_DIR/$(basename "${INPUT%.ipa}")-${BUNDLE_ID}.ipa"

( cd "$WORK" && ditto -c -k --sequesterRsrc --keepParent Payload "$OUT" )

echo "Wrote: $OUT"
echo "CFBundleIdentifier: $(plutil -extract CFBundleIdentifier raw -o - "$APP/Info.plist")"
