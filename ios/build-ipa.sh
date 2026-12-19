#!/usr/bin/env bash
# 在 macOS 上打 ipa。前置：Xcode + xcodegen（brew install xcodegen）
# 用法：
#   export DEVELOPMENT_TEAM=你的团队ID
#   export TEAM_ID=$DEVELOPMENT_TEAM
#   export PROVISIONING_PROFILE_SPECIFIER=你的描述文件名
#   ./build-ipa.sh enterprise|adhoc
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:-enterprise}"
OPTS="ExportOptions-${MODE}.plist"
[ -f "$OPTS" ] || { echo "缺少 $OPTS"; exit 1; }

command -v xcodegen >/dev/null || { echo "先装 XcodeGen: brew install xcodegen"; exit 1; }
: "${DEVELOPMENT_TEAM:?先 export DEVELOPMENT_TEAM=你的团队ID（Xcode 账号页里能查到）}"
: "${PROVISIONING_PROFILE_SPECIFIER:?先 export PROVISIONING_PROFILE_SPECIFIER=描述文件名}"

# 占位符没替换就直接停，别等 xcodebuild 报一堆看不懂的错误
if grep -q "YOUR_TEAM_ID\|你的 Ad Hoc 描述文件名称" "$OPTS"; then
  cp "$OPTS" "build/ExportOptions-${MODE}.plist" 2>/dev/null || { mkdir -p build; cp "$OPTS" "build/ExportOptions-${MODE}.plist"; }
  PB=/usr/libexec/PlistBuddy
  [ -x "$PB" ] || { echo "缺少 PlistBuddy"; exit 1; }
  $PB -c "Set :teamID ${DEVELOPMENT_TEAM}" "build/ExportOptions-${MODE}.plist"
  $PB -c "Set :provisioningProfiles:com.im.app ${PROVISIONING_PROFILE_SPECIFIER}" "build/ExportOptions-${MODE}.plist"
  OPTS="build/ExportOptions-${MODE}.plist"
fi

xcodegen generate
rm -rf build/Jishi.xcarchive
xcodebuild -project Jishi.xcodeproj \
  -scheme Jishi \
  -configuration Release \
  -archivePath build/Jishi.xcarchive \
  -allowProvisioningUpdates \
  archive

xcodebuild -exportArchive \
  -archivePath build/Jishi.xcarchive \
  -exportPath build \
  -exportOptionsPlist "$OPTS" \
  -allowProvisioningUpdates

ls -la build/*.ipa
echo "== 把 build/*.ipa 传到服务器 /opt/im/dist/，并在 version.json 里写 ios.ipa.url =="
