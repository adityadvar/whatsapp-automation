#!/bin/zsh
# Builds, signs and installs ~/Applications/WAExport.app.
# Signing uses the local certificate made by scripts/make-signing-identity.sh,
# so the app keeps the same identity (and its privacy grant) across rebuilds.
# The app is assembled and signed in a temp folder and only swapped in once it
# verifies, so a failed build never leaves a broken app installed.
set -euo pipefail

repo="${0:A:h:h}"
app="$HOME/Applications/WAExport.app"
signing="$HOME/Library/Application Support/wa-export/signing"
keychain="$signing/wa-sign.keychain-db"

build="$(mktemp -d)"
trap 'rm -rf "$build"; security lock-keychain "$keychain" 2>/dev/null || true' EXIT

staged="$build/WAExport.app"
mkdir -p "$staged/Contents/MacOS"
swiftc -O -o "$staged/Contents/MacOS/WAExport" "$repo"/helper/*.swift -lsqlite3
cp "$repo/helper/Info.plist" "$staged/Contents/Info.plist"

security unlock-keychain -p "$(<"$signing/keychain-password")" "$keychain"
codesign --force --keychain "$keychain" --sign "WA Export Local Signing" \
  --identifier local.wa-export "$staged"
codesign --verify --strict "$staged"

mkdir -p "$HOME/Applications"
rm -rf "$app.old"
[[ -e "$app" ]] && mv "$app" "$app.old"
mv "$staged" "$app"
rm -rf "$app.old"
echo "installed: $app"
