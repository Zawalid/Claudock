#!/bin/bash
# Builds "build/Claudock.app" from this repository.
#
# Usage: scripts/bundle.sh [--check-only]
#
#   --check-only   print the plan and check the paths and tools, build nothing, write nothing
#
#   SIGN_IDENTITY  a "Developer ID Application: ..." certificate to sign with (hardened runtime and timestamp, ready
#                  for notarization). Unset signs ad hoc, which is enough to run the app on the Mac that built it.
#   UNIVERSAL=1    build for Apple silicon and Intel; without it, for this Mac only.
#
# Steps: release build (swift build -c release), the icon (assets/AppIcon.png through scripts/make-app-icon.swift, compiled into build/), the
# bundle assembled in a new folder under build/, everything inside it signed first and the bundle last (no --deep
# signing), then `codesign --verify --deep --strict`. A previous "build/Claudock.app" is moved aside to
# build/.old-<stamp> and that one folder is removed afterwards. Nothing outside the repository is touched.
set -euo pipefail

check_only=0
for argument in "$@"; do
  case "$argument" in
    --check-only) check_only=1 ;;
    *) echo "usage: scripts/bundle.sh [--check-only]" >&2; exit 1 ;;
  esac
done

repo="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$repo"

app_name="Claudock"
bundle_id="com.zawalid.claude-accounts"
executable="ClaudeAccountsApp"
version="$(tr -d '[:space:]' < "$repo/VERSION")"
# Where the app looks for a newer release, and the key that release must be signed with (public, safe to commit).
# Without a key (a bare swift run) the updater is not started at all.
feed_url="https://github.com/Zawalid/Claudock/releases/latest/download/appcast.xml"
sparkle_public_key="T25q/UOCDVX1Kdct9SlS54jbv0Sp+4zZCbvrqUa+j8Q="
# An ad hoc signature changes with every build, so macOS asks for folder access again each time. To keep one answer,
# name a certificate for this checkout: git config claudock.signIdentity "Developer ID Application: ..."
identity="${SIGN_IDENTITY:-$(git -C "$repo" config --get claudock.signIdentity || echo -)}"
arch_flags=()
[ "${UNIVERSAL:-0}" = 1 ] && arch_flags=(--arch arm64 --arch x86_64)
build_dir="$repo/build"
app="$build_dir/$app_name.app"
stamp="$(date +%Y%m%d-%H%M%S)-$$"
staging="$build_dir/.staging-$stamp/$app_name.app"

fail() { echo "bundle.sh: $*" >&2; exit 1; }

# The build folder must be a real folder inside this repository (not a link that leads elsewhere).
if [ -L "$build_dir" ]; then fail "$build_dir is a symbolic link; refusing"; fi
if [ -e "$build_dir" ]; then
  resolved="$(cd "$build_dir" && pwd -P)"
  case "$resolved" in
    "$repo"/*) ;;
    *) fail "$build_dir resolves to $resolved, outside the repository; refusing" ;;
  esac
fi
case "$app" in "$repo"/build/*) ;; *) fail "unexpected bundle path $app" ;; esac
if [ -L "$app" ]; then fail "$app is a symbolic link; refusing"; fi
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || fail "VERSION must look like 1.2.3, found '$version'"

for tool in swift swiftc codesign iconutil plutil install_name_tool ditto; do
  command -v "$tool" > /dev/null || fail "$tool not found"
done

echo "version:    $version"
echo "bundle id:  $bundle_id"
echo "bundle:     $app"
echo "  $app_name.app/Contents/MacOS/$executable"
echo "  $app_name.app/Contents/Helpers/claude-accounts"
echo "  $app_name.app/Contents/Resources/ClaudeLauncher"
echo "  $app_name.app/Contents/Resources/AppIcon.icns"
echo "  $app_name.app/Contents/Frameworks/Sparkle.framework"
echo "  $app_name.app/Contents/Info.plist"

if [ "$check_only" -eq 1 ]; then
  echo "check only: nothing built"
  exit 0
fi

echo "building (release)..."
for product in "$executable" claude-accounts ClaudeLauncher; do
  swift build -c release ${arch_flags[@]+"${arch_flags[@]}"} --product "$product"
done
products="$(swift build -c release ${arch_flags[@]+"${arch_flags[@]}"} --show-bin-path)"
[ -d "$products/Sparkle.framework" ] || fail "missing $products/Sparkle.framework"
for product in "$executable" claude-accounts ClaudeLauncher; do
  [ -x "$products/$product" ] || fail "missing release product $products/$product"
done

echo "making the icon..."
mkdir -p "$build_dir/.tools"
swiftc -O "$repo/scripts/make-app-icon.swift" -o "$build_dir/.tools/make-app-icon"
"$build_dir/.tools/make-app-icon" "$repo/assets/AppIcon.png" "$build_dir/AppIcon.icns" > /dev/null

echo "assembling..."
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Helpers" "$staging/Contents/Resources" "$staging/Contents/Frameworks"
ditto "$products/Sparkle.framework" "$staging/Contents/Frameworks/Sparkle.framework"
cp "$products/$executable" "$staging/Contents/MacOS/$executable"
cp "$products/claude-accounts" "$staging/Contents/Helpers/claude-accounts"
cp "$products/ClaudeLauncher" "$staging/Contents/Resources/ClaudeLauncher"
cp "$build_dir/AppIcon.icns" "$staging/Contents/Resources/AppIcon.icns"
chmod 755 "$staging/Contents/MacOS/$executable" "$staging/Contents/Helpers/claude-accounts" \
  "$staging/Contents/Resources/ClaudeLauncher"
# SwiftPM links Sparkle next to the executable; in the bundle it lives in Frameworks.
install_name_tool -add_rpath @executable_path/../Frameworks "$staging/Contents/MacOS/$executable"

cat > "$staging/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>$app_name</string>
  <key>CFBundleExecutable</key><string>$executable</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$app_name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSAppleEventsUsageDescription</key><string>$app_name hands a conversation or a folder to the Claude window of the account you chose.</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT licence. Not affiliated with Anthropic.</string>
  <key>SUFeedURL</key><string>$feed_url</string>
  <key>SUPublicEDKey</key><string>$sparkle_public_key</string>
  <key>SUEnableAutomaticChecks</key><false/>
  <key>SUAllowsAutomaticUpdates</key><false/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
plutil -lint "$staging/Contents/Info.plist" > /dev/null

echo "signing ($identity)..."
if [ "$identity" = "-" ]; then
  signing=(--timestamp=none)
else
  signing=(--options runtime --timestamp)
fi
sign() { codesign --force --sign "$identity" "${signing[@]}" "$@"; }
# Sparkle's own helpers, inside out: notarization rejects them if they keep the signature they came with.
sparkle="$staging/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$sparkle/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
sign "$sparkle/Autoupdate"
sign "$sparkle/Updater.app"
sign "$staging/Contents/Frameworks/Sparkle.framework"
sign --identifier "$bundle_id.cli" "$staging/Contents/Helpers/claude-accounts"
sign --identifier "$bundle_id.launcher-template" "$staging/Contents/Resources/ClaudeLauncher"
sign --entitlements "$repo/scripts/Claudock.entitlements" "$staging"
codesign --verify --deep --strict "$staging"

# Swap into place: the previous bundle is moved aside, the new one moved in, then the aside folder removed.
old=""
if [ -e "$app" ]; then
  old="$build_dir/.old-$stamp"
  mkdir "$old"
  mv "$app" "$old/"
fi
mv "$staging" "$app"
rmdir "$build_dir/.staging-$stamp"
if [ -n "$old" ]; then
  rm -r "$old"
fi

codesign --verify --deep --strict "$app"
echo "verified: codesign --verify --deep --strict passed"
echo "$app"
