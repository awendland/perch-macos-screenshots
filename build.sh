#!/bin/sh
set -eu
cd "$(dirname "$0")"
version=2.11.2
digest=5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528
sdk=.build/sparkle
mkdir -p "$sdk" build
archive="$sdk/Sparkle-$version.tar.xz"
if [ ! -f "$archive" ]; then
    curl -fLsS --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "$digest  $archive" | shasum -a 256 -c -
tar xf "$archive" -C "$sdk" Sparkle.framework bin LICENSE
app=build/Perch.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -target "$arch-apple-macos26.0" -module-name Perch \
        -D PERCH_UPDATES -F "$sdk" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
        Sources/Perch/*.swift -o "build/Perch-$arch"
done
lipo -create build/Perch-arm64 build/Perch-x86_64 -output "$app/Contents/MacOS/Perch"
ditto "$sdk/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp "$sdk/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE"
cp Support/Info.plist "$app/Contents/Info.plist"
cp Support/Perch.icns "$app/Contents/Resources/Perch.icns"
./sign.sh "$app"
codesign --verify --deep --strict "$app"
