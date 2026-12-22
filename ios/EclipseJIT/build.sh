#!/bin/bash
set -euo pipefail
app="$1"
src="$RUNNER_TEMP/stik-src"
out="$RUNNER_TEMP/stik-build"
revision=a9ccad90c7a8cb547f77ff338890e6633a65ac43
products="$out/Build/Products/Release-iphoneos"
if [[ ! -f "$products/StikJIT.framework/StikJIT" || ! -f "$src/LICENSE" ]]; then
git init -q "$src"
git -C "$src" fetch -q --depth=1 https://github.com/StikDebug/StikJIT.git "$revision"
git -C "$src" checkout -q --detach FETCH_HEAD
test "$(git -C "$src" rev-parse HEAD)" = "$revision"
command -v xcodegen >/dev/null || HOMEBREW_NO_AUTO_UPDATE=1 brew install --force-bottle xcodegen
(
  cd "$src"
  xcodegen generate
  xcodebuild -quiet -project StikJIT.xcodeproj -scheme StikJIT -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$out" \
    BUILD_LIBRARY_FOR_DISTRIBUTION=NO CODE_SIGNING_ALLOWED=NO build
)
fi
ext="$app/PlugIns/EclipseJIT.appex"
mkdir -p "$ext"
ditto "$products/StikJIT.framework" "$app/Frameworks/StikJIT.framework"
cp "$src/LICENSE" "$app/StikJIT-LICENSE.txt"
echo "StikJIT source (MPL-2.0): https://github.com/StikDebug/StikJIT/tree/$revision" > "$app/StikJIT-SOURCE.txt"
cp ios/EclipseJIT/Info.plist "$ext/Info.plist"
for key in CFBundleVersion CFBundleShortVersionString; do
  plutil -replace "$key" -string "$(plutil -extract "$key" raw "$app/Info.plist")" "$ext/Info.plist"
done
xcrun --sdk iphoneos swiftc -O -swift-version 5 -target arm64-apple-ios17.4 \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -application-extension -parse-as-library \
  -module-name EclipseJIT -F "$products" -I "$src/idevice" -I "$src/iokit" \
  -framework StikJIT -framework Foundation -framework UIKit \
  -Xlinker -e -Xlinker _NSExtensionMain -Xlinker -rpath -Xlinker @executable_path/../../Frameworks \
  ios/EclipseJIT/Helper.swift -o "$ext/EclipseJIT"
plutil -lint "$ext/Info.plist"
lipo "$ext/EclipseJIT" -verify_arch arm64
lipo "$app/Frameworks/StikJIT.framework/StikJIT" -verify_arch arm64
otool -L "$ext/EclipseJIT" | grep -F '@rpath/StikJIT.framework/StikJIT'
