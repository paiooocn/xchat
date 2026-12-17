#!/usr/bin/env bash
# 在项目根目录运行。Flutter 3.47.7 构建时自动迁移部署目标到 macOS 12.0。
set -euo pipefail

variant=${1:-universal}
case "$variant" in
  universal) archs=(x86_64 arm64) ;;
  arm64) archs=(arm64) ;;
  *) echo "Usage: bash dist/package_macos.sh [universal|arm64] [XChat|SixChat]" >&2; exit 2 ;;
esac

case "${2:-XChat}" in
  XChat) product=xchat; slug=xchat ;;
  SixChat) product=SixChat; slug=sixchat ;;
  *) echo "Unknown brand: $2" >&2; exit 2 ;;
esac
app="build/macos/Build/Products/Release/$product.app"
plist="$app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
minimum=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")

check_minimum() {
  if ! [[ "$1" =~ ^((10|11)([.][0-9]+)*|12([.]0+)*)$ ]]; then
    echo "无法确认支持 macOS 12.0: $2 (minOS=$1)" >&2
    exit 1
  fi
}

check_minimum "$minimum" "$plist"
lipo "$app/Contents/MacOS/$product" -verify_arch "${archs[@]}"
if [[ "$variant" == arm64 && "$(lipo -archs "$app/Contents/MacOS/$product")" != arm64 ]]; then
  echo "ARM64 包的主程序必须是纯 arm64 架构" >&2
  exit 1
fi
# 检查内嵌框架和动态库是否支持目标架构。
while IFS= read -r -d '' binary; do
  kind=$(file -b "$binary")
  [[ "$kind" == *Mach-O* ]] || continue
  echo "Checking $binary"
  lipo "$binary" -verify_arch "${archs[@]}"
  for arch in "${archs[@]}"; do
    min=$(otool -arch "$arch" -l "$binary" | awk '
      $1 == "cmd" { cmd=$2 }
      cmd == "LC_BUILD_VERSION" && $1 == "minos" { print $2 }
      cmd == "LC_VERSION_MIN_MACOSX" && $1 == "version" { print $2 }
    ')
    check_minimum "$min" "$binary ($arch)"
  done
done < <(find "$app/Contents" -type f -print0)

codesign --verify --deep --strict "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "dist/${slug}-v${version}-macos-${variant}.zip"
