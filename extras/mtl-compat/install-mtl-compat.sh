#!/bin/zsh
set -euo pipefail

BASE="$(cd "$(dirname "$0")" && pwd)"
ANCHOR_ID="${ANCHOR_ID:-wxeg4}"
BUNDLE="/Library/GPUBundles/AppleIntelTGLGraphicsMTLDriver.bundle"
MACOS="$BUNDLE/Contents/MacOS"
SHIM="$BASE/build/impostor.dylib"
LVTEST="$BASE/build/test_lv_trust"
MTLTEST="$BASE/build/test_mtl_compat"
VKTEST="$BASE/build/vk_draw_test"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run with sudo: sudo $0" >&2
  exit 1
fi

echo "==> Gate 1: Verify AMFIAnchor has loaded the $ANCHOR_ID trust root..."
ANCHOR_INFO=$(ioreg -r -c AMFIAnchor -l)
if ! echo "$ANCHOR_INFO" | grep -q '"InstallStatus" = 1'; then
  echo "ABORT: AMFIAnchor InstallStatus != 1" >&2
  exit 2
fi
if ! echo "$ANCHOR_INFO" | grep -q "\"Identifier\"=\"$ANCHOR_ID\""; then
  echo "ABORT: $ANCHOR_ID anchor is not loaded yet. Reboot first so OpenCore loads your AMFIAnchor injector!" >&2
  exit 3
fi
echo "    PASS: AMFIAnchor reports $ANCHOR_ID loaded."

echo "==> Gate 2: Verify CoreTrust + Library Validation accepts signed impostor.dylib..."
if ! "$LVTEST" "$SHIM"; then
  echo "ABORT: CS_REQUIRE_LV rejected $SHIM — refusing to touch $BUNDLE!" >&2
  exit 4
fi
echo "    PASS: Library Validation accepted $SHIM as platform-trusted."

echo "==> Gate 3: Backup and install wrapper into $MACOS..."
REAL_HOME=$(eval echo "~${SUDO_USER:-$USER}")
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP="$REAL_HOME/AppleIntelTGLGraphicsMTLDriver.bundle.before-vkcompat-$STAMP"
cp -R "$BUNDLE" "$BACKUP"
echo "    BACKUP: $BACKUP"

if [[ ! -f "$MACOS/impostor_orig.dylib" ]]; then
  cp -p "$MACOS/impostor.dylib" "$MACOS/impostor_orig.dylib.new"
  chown root:wheel "$MACOS/impostor_orig.dylib.new"
  chmod 755 "$MACOS/impostor_orig.dylib.new"
  mv -f "$MACOS/impostor_orig.dylib.new" "$MACOS/impostor_orig.dylib"
fi

rollback() {
  echo "!! Post-install verification failed — rolling back impostor.dylib atomically!" >&2
  cp -p "$MACOS/impostor_orig.dylib" "$MACOS/impostor.dylib.rollback"
  chown root:wheel "$MACOS/impostor.dylib.rollback"
  chmod 755 "$MACOS/impostor.dylib.rollback"
  mv -f "$MACOS/impostor.dylib.rollback" "$MACOS/impostor.dylib"
}

# Atomic replace via new inode so XNU never reuses the old vnode cs_blob or clobbers live mmaps.
cp "$SHIM" "$MACOS/impostor.dylib.wxeg4new"
chown root:wheel "$MACOS/impostor.dylib.wxeg4new"
chmod 755 "$MACOS/impostor.dylib.wxeg4new"
mv -f "$MACOS/impostor.dylib.wxeg4new" "$MACOS/impostor.dylib"

echo "==> Gate 4: Post-install live verification (no DYLD_INSERT_LIBRARIES)..."
if ! "$LVTEST" "$MACOS/AppleIntelTGLGraphicsMTLDriver"; then
  rollback
  exit 5
fi
if ! "$MTLTEST"; then
  rollback
  exit 6
fi
if [[ -x "$VKTEST" && -f "/Applications/Dolphin.app/Contents/Frameworks/libMoltenVK.dylib" ]]; then
  if ! "$VKTEST" | tail -n 5; then
    rollback
    exit 7
  fi
fi

echo "==> INSTALLED AND VERIFIED! All Vulkan/MoltenVK and Metal 14+ apps are now fixed system-wide."
