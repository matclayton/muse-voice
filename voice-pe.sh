#!/usr/bin/env bash
# Build / flash the Muse Gadget SDK firmware for the Home Assistant Voice PE.
#
#   ./voice-pe.sh build
#   ./voice-pe.sh flash   [PORT]
#   ./voice-pe.sh monitor [PORT]
#   ./voice-pe.sh flash-monitor [PORT]
#
# Reads the Muse SDK token from .sdk-token (gitignored) and writes it into the
# build directory's sdkconfig. The token is never printed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SDK="$ROOT/muse-gadget-sdk/esp32"
BOARD=home-assistant-voice
BUILD_DIR="$SDK/build-$BOARD"
ACTION="${1:-build}"
PORT="${2:-}"

# ESP-IDF v6.0.3 was installed with Python 3.12; the system python3 is newer.
export PATH="/opt/homebrew/opt/python@3.12/libexec/bin:$PATH"
IDF_DIR="${IDF_PATH:-$HOME/esp/esp-idf-v6.0.3}"
# shellcheck disable=SC1091
. "$IDF_DIR/export.sh" >/dev/null

# Our patches on top of the pinned SDK (patches/*.patch, in order). Skip any
# already applied; stop if one no longer applies (the SDK moved).
for p in "$ROOT"/patches/*.patch; do
  [ -e "$p" ] || continue
  if git -C "$ROOT/muse-gadget-sdk" apply --reverse --check "$p" 2>/dev/null; then
    continue
  fi
  git -C "$ROOT/muse-gadget-sdk" apply "$p" || { echo "error: $(basename "$p") does not apply" >&2; exit 1; }
  echo "patch applied: $(basename "$p")"
done

if [ "$ACTION" = build ] || [ ! -f "$BUILD_DIR/sdkconfig" ]; then
  TOKEN_FILE="$ROOT/.sdk-token"
  [ -f "$TOKEN_FILE" ] || { echo "error: $TOKEN_FILE missing" >&2; exit 1; }

  # Generate sdkconfig from the board's defaults on first use.
  if [ ! -f "$BUILD_DIR/sdkconfig" ]; then
    (cd "$SDK" && idf.py -B "$BUILD_DIR" -DIDF_TARGET=esp32s3 \
      -DSDKCONFIG="$BUILD_DIR/sdkconfig" \
      -DSDKCONFIG_DEFAULTS="sdkconfig.defaults;devices/sdkconfig.$BOARD" \
      reconfigure >/dev/null)
  fi

  # Inject the token without echoing it.
  python3 - "$TOKEN_FILE" "$BUILD_DIR/sdkconfig" <<'PY'
import hashlib, re, sys
tok = open(sys.argv[1]).read().strip()
assert tok.startswith("mgst_"), "token must start with mgst_"
path = sys.argv[2]
cfg = open(path).read()
line = f'CONFIG_GADGET_SDK_TOKEN="{tok}"'
cfg, n = re.subn(r'^(# )?CONFIG_GADGET_SDK_TOKEN[= ].*$', line, cfg, flags=re.M)
if n == 0:
    cfg += line + "\n"
open(path, "w").write(cfg)
print(f"sdk token set: len={len(tok)} sha256={hashlib.sha256(tok.encode()).hexdigest()[:8]}")
PY

  # Apply our overlay (sdkconfig.voice-pe) on top of the SDK's board config.
  python3 - "$ROOT/sdkconfig.voice-pe" "$BUILD_DIR/sdkconfig" <<'PY'
import re, sys
overlay, path = sys.argv[1], sys.argv[2]
cfg = open(path).read()
for raw in open(overlay):
    m = re.match(r'^(CONFIG_[A-Z0-9_]+)=(.*)$', raw.strip())
    if not m:
        continue
    key, line = m.group(1), raw.strip()
    cfg, n = re.subn(rf'^(# )?{key}(=.*| is not set)$', line, cfg, flags=re.M)
    if n == 0:
        cfg += line + "\n"
    print(f"overlay: {line}")
open(path, "w").write(cfg)
PY
fi

cd "$SDK"
exec tools/board.sh "$BOARD" "$ACTION" ${PORT:+"$PORT"}
