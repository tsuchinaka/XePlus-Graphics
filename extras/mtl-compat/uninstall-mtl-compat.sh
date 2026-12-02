#!/bin/zsh
set -euo pipefail

MACOS="/Library/GPUBundles/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS"
if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run with sudo: sudo $0" >&2
  exit 1
fi
if [[ ! -f "$MACOS/impostor_orig.dylib" ]]; then
  echo "Nothing to roll back: $MACOS/impostor_orig.dylib not found." >&2
  exit 1
fi
cp -p "$MACOS/impostor_orig.dylib" "$MACOS/impostor.dylib.restore"
chown root:wheel "$MACOS/impostor.dylib.restore"
chmod 755 "$MACOS/impostor.dylib.restore"
mv -f "$MACOS/impostor.dylib.restore" "$MACOS/impostor.dylib"
rm -f "$MACOS/impostor_orig.dylib"
echo "RESTORED original $MACOS/impostor.dylib"
