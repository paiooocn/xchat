#!/usr/bin/env bash
# 同一架构依次构建两个品牌。只改变显示名和产品名，保留 Bundle ID。
set -euo pipefail
variant=${1:-universal}
case "$variant" in
  universal) flag=--no-enable-macos-arm64-only ;;
  arm64) flag=--enable-macos-arm64-only ;;
  *) echo "Unknown variant: $variant" >&2; exit 2 ;;
esac

# Flutter 3.47.7 的原生资源编译目标独立于 Xcode，硬编码为 13。
# 仅在 GitHub 托管的临时 SDK 重新编译 flutter_tools，保留产物检查。
# https://github.com/flutter/flutter/issues/145104
if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; then
  sdk="${FLUTTER_ROOT:?Missing Flutter SDK path}"
  source_file="$sdk/packages/flutter_tools/lib/src/isolated/native_assets/macos/native_assets.dart"
  grep -qx 'const targetMacOSVersion = 13;' "$source_file" || {
    echo "::error::Flutter native asset target changed. Review macOS 12 support."
    exit 1
  }
  sed -i '' 's/^const targetMacOSVersion = 13;$/const targetMacOSVersion = 12;/' "$source_file"
  grep -qx 'const targetMacOSVersion = 12;' "$source_file"
  # 让 flutter 启动脚本自动重建快照。
  : > "$sdk/bin/cache/flutter_tools.stamp"
fi

flutter config --enable-macos-desktop "$flag"
flutter pub get
flutter build macos --release --no-pub --dart-define=APP_BRAND_NAME=XChat
bash dist/package_macos.sh "$variant" XChat

config=macos/Runner/Configs/AppInfo.xcconfig
backup=$(mktemp)
cp "$config" "$backup"
trap 'cp "$backup" "$config" && rm -f "$backup"' EXIT
sed 's/^PRODUCT_NAME = xchat$/PRODUCT_NAME = SixChat/' "$backup" > "$config"
grep -qx 'PRODUCT_NAME = SixChat' "$config"
flutter build macos --release --no-pub --dart-define=APP_BRAND_NAME=SixChat
bash dist/package_macos.sh "$variant" SixChat
