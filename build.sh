#!/bin/zsh
set -eu
if (( $# > 1 )) || [[ $# == 1 && ${1:-} != --keep-app ]]; then
    echo "用法：zsh build.sh [--keep-app]" >&2
    exit 2
fi
cd "${0:A:h}"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/猫猫光标.app"
icons="$stage/AppIcon.iconset"
mkdir -p "$app/Contents/"{MacOS,Resources} "$icons" dist
xcrun swift Assets/MakeIcon.swift "$stage/icon.png"
for size in 16 32 128 256 512; do
    sips -z $size $size "$stage/icon.png" --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -z $((size*2)) $((size*2)) "$stage/icon.png" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
cp Resources/yarn.js macOS/{animals,Geometry}.js LICENSE "$app/Contents/Resources/"
cp -R macOS/Sounds "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
arch=${CATCURSOR_ARCH:-$(uname -m)}
case "$arch" in
    arm64|x86_64) ;;
    *) echo "CATCURSOR_ARCH 仅支持 arm64 或 x86_64" >&2; exit 2 ;;
esac
xcrun swiftc -O -target "$arch-apple-macosx14.0" -whole-module-optimization main.swift macOS/*.swift -o "$app/Contents/MacOS/CatCursor"
strip -x "$app/Contents/MacOS/CatCursor"
xattr -cr "$app"
codesign --force --sign - --options runtime --entitlements macOS/CatCursor.entitlements "$app"
codesign --verify --strict "$app"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/CatCursor.zip"
mv "$stage/CatCursor.zip" "dist/CatCursor-macOS-$arch.zip"
[[ ${1:-} == --keep-app ]] || exit 0
if [[ -d "dist/猫猫光标.app" ]]; then
    mv "dist/猫猫光标.app" "$stage/previous.app"
fi
ditto --norsrc --noextattr "$app" "dist/猫猫光标.app"
codesign --verify "dist/猫猫光标.app"
