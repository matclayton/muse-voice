#!/usr/bin/env bash
# Build / flash the Muse Gadget SDK firmware for the Home Assistant Voice PE.
#
#   ./voice-pe.sh build
#   ./voice-pe.sh flash   [PORT]
#   ./voice-pe.sh monitor [PORT]
#   ./voice-pe.sh flash-monitor [PORT]
#   ./voice-pe.sh save-patch [NNNN-name.patch]   # SDK edits -> patches/
#   ./voice-pe.sh esptool ARGS...                # esptool, environment set up
#
# README.md has the full setup and workflow.
#
# Reads the Muse SDK token from .sdk-token (gitignored) and writes it into the
# build directory's sdkconfig. The token is never printed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SDK_REPO="$ROOT/muse-gadget-sdk"
SDK="$SDK_REPO/esp32"
BOARD=home-assistant-voice
BUILD_DIR="$SDK/build-$BOARD"
OVERLAY="$ROOT/sdkconfig.voice-pe"
WAKE_PATCH="$ROOT/patches/0002-voice-pe-hey-muse-wake-word.patch"
ACTION="${1:-build}"
PORT="${2:-}"

# The same settings as the SDK's tools/board.sh home-assistant-voice, plus our
# overlay as the last defaults file.
TARGET=esp32s3
DEFAULTS="sdkconfig.defaults;devices/sdkconfig.$BOARD;$OVERLAY"

# ESP-IDF v6.0.3's export.sh uses the first python3 on PATH and needs the one
# install.sh ran with. On macOS with Homebrew that's python@3.12 (a newer
# system python3 fails with "virtual environment ... not found"); set
# IDF_PYTHON_DIR to another python3's directory to override.
PY_DIR="${IDF_PYTHON_DIR:-/opt/homebrew/opt/python@3.12/libexec/bin}"
[ -d "$PY_DIR" ] && export PATH="$PY_DIR:$PATH"
IDF_DIR="${IDF_PATH:-$HOME/esp/esp-idf-v6.0.3}"
[ -f "$IDF_DIR/export.sh" ] || { echo "error: ESP-IDF v6.0.3 not found at $IDF_DIR (set IDF_PATH)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$IDF_DIR/export.sh" >/dev/null

# esptool: ESP-IDF's esptool with the environment set up, for backups and
# erases (README.md), e.g. ./voice-pe.sh esptool --port PORT read-mac
if [ "$ACTION" = esptool ]; then
  shift
  exec python -m esptool "$@"
fi

# save-patch: write the SDK's working tree into a patch, as the difference
# from the pinned commit plus every earlier patch. Run it after editing the
# SDK's files, before building.
if [ "$ACTION" = save-patch ]; then
  # The last patch, or a new one named as the second argument (e.g.
  # 0004-something.patch). It gets everything the patches before it don't
  # have, so only the last patch can be rewritten this way.
  shopt -s nullglob
  all=("$ROOT"/patches/*.patch)
  if [ -n "$PORT" ]; then
    target="$ROOT/patches/$(basename "$PORT")"
  else
    target="${all[${#all[@]}-1]}"
  fi
  idx="$(mktemp)"
  trap 'rm -f "$idx"' EXIT
  rm -f "$idx"
  export GIT_INDEX_FILE="$idx"
  git -C "$SDK_REPO" read-tree HEAD
  for p in "${all[@]}"; do
    [[ "$(basename "$p")" < "$(basename "$target")" ]] || continue
    git -C "$SDK_REPO" apply --cached "$p"
  done
  # New files, so the diff shows them.
  git -C "$SDK_REPO" ls-files --others --exclude-standard -- esp32 |
    { grep -v '^esp32/build-\|^esp32/managed_components/\|^esp32/dependencies.lock' || true; } |
    while read -r f; do git -C "$SDK_REPO" add -N -- "$f"; done
  git -C "$SDK_REPO" diff -- esp32 > "$target"
  echo "saved $(basename "$target")"
  exit 0
fi

# Our patches on top of the pinned SDK (patches/*.patch, in order). The SDK's
# tree must be either the pinned commit untouched (the patches are applied
# now) or exactly the pinned commit plus every patch (nothing to do). Anything
# else is an SDK edit not saved yet (./voice-pe.sh save-patch) or an SDK that
# moved. Patches are checked as a stack: later ones change the context around
# earlier ones, so one can't be tested on its own.
stack_idx="$(mktemp)"
rm -f "$stack_idx"
GIT_INDEX_FILE="$stack_idx" git -C "$SDK_REPO" read-tree HEAD
for p in "$ROOT"/patches/*.patch; do
  [ -e "$p" ] || continue
  GIT_INDEX_FILE="$stack_idx" git -C "$SDK_REPO" apply --cached "$p" || {
    rm -f "$stack_idx"
    echo "error: $(basename "$p") does not apply to the pinned SDK" >&2
    exit 1
  }
done
if GIT_INDEX_FILE="$stack_idx" git -C "$SDK_REPO" diff --quiet -- esp32; then
  : # already the pinned SDK plus every patch
elif git -C "$SDK_REPO" diff --quiet HEAD -- esp32 &&
     [ -z "$(git -C "$SDK_REPO" ls-files --others --exclude-standard -- esp32)" ]; then
  for p in "$ROOT"/patches/*.patch; do
    [ -e "$p" ] || continue
    git -C "$SDK_REPO" apply "$p"
    echo "patch applied: $(basename "$p")"
  done
else
  rm -f "$stack_idx"
  echo "error: the SDK's files differ from the pinned SDK plus patches/ (edited the SDK? run ./voice-pe.sh save-patch)" >&2
  exit 1
fi
rm -f "$stack_idx"

if [ "$ACTION" = build ] || [ ! -f "$BUILD_DIR/sdkconfig" ]; then
  TOKEN_FILE="$ROOT/.sdk-token"
  [ -f "$TOKEN_FILE" ] || { echo "error: $TOKEN_FILE missing" >&2; exit 1; }
  mkdir -p "$BUILD_DIR"
  touch "$BUILD_DIR/sdkconfig"

  # Our overlay is the last defaults file, but defaults only fill in what the
  # sdkconfig lacks, so drop its keys from the sdkconfig first: the overlay
  # then always wins. (Rewriting the values in the sdkconfig instead didn't
  # hold: a dependency change re-runs configuration, which reset options that
  # depend on symbols from other components to their defaults.)
  python3 - "$OVERLAY" "$BUILD_DIR/sdkconfig" <<'PY'
import re, sys
overlay, path = sys.argv[1], sys.argv[2]
keys = [m.group(1) for raw in open(overlay)
        if (m := re.match(r'^(CONFIG_[A-Z0-9_]+)=', raw.strip()))]
cfg = open(path).read()
for key in keys:
    cfg = re.sub(rf'^(# )?{key}(=.*| is not set)\n', '', cfg, flags=re.M)
    print(f"overlay: {key}")
open(path, "w").write(cfg)
PY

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
fi

case "$ACTION" in
  build)         IDF_ACTIONS=(build) ;;
  flash)         IDF_ACTIONS=(flash) ;;
  monitor)       IDF_ACTIONS=(monitor) ;;
  flash-monitor) IDF_ACTIONS=(flash monitor) ;;
  *) echo "error: unknown action '$ACTION'" >&2; exit 2 ;;
esac

PORT_ARGS=()
if [ "$ACTION" != build ]; then
  if [ -z "$PORT" ]; then
    # The S3's own USB-Serial-JTAG: macOS, then Linux.
    shopt -s nullglob
    FOUND=(/dev/cu.usbmodem* /dev/ttyACM*)
    [ "${#FOUND[@]}" -eq 1 ] || {
      echo "error: pass the port; found: ${FOUND[*]:-none}" >&2; exit 1; }
    PORT="${FOUND[0]}"
  fi
  echo ">> $BOARD on $PORT"
  PORT_ARGS=(-p "$PORT")
fi

cd "$SDK"
exec idf.py -B "$BUILD_DIR" \
  -DIDF_TARGET="$TARGET" \
  -DSDKCONFIG="$BUILD_DIR/sdkconfig" \
  -DSDKCONFIG_DEFAULTS="$DEFAULTS" \
  ${PORT_ARGS[@]+"${PORT_ARGS[@]}"} "${IDF_ACTIONS[@]}"
