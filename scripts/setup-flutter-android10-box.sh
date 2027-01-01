#!/usr/bin/env bash
set -euo pipefail

# One-time setup for non-rooted Android 10 TV Box running Flutter KidsTVGuard TV
# (com.kidstvguard.flutter.tv_client)
# Usage:
#   ./scripts/setup-flutter-android10-box.sh                # uses already connected adb device
#   ./scripts/setup-flutter-android10-box.sh 192.168.1.50   # connects over Wi-Fi ADB first

PKG="com.kidstvguard.flutter.tv_client"
ACC_SERVICE="$PKG/.TvRemoteAccessibilityService"

if [[ $# -ge 1 ]]; then
  TARGET="$1"
  if [[ "$TARGET" != *:* ]]; then
    TARGET="${TARGET}:5555"
  fi
  echo "Connecting to Android TV Box at $TARGET..."
  adb connect "$TARGET"
fi

echo "1/4 Allowing PROJECT_MEDIA (suppresses 'Start now?' on most Android 10 ROMs)..."
adb shell appops set "$PKG" PROJECT_MEDIA allow

echo "2/4 Whitelisting from battery optimization / Doze..."
adb shell dumpsys deviceidle whitelist +"$PKG"

echo "3/4 Enabling TvRemoteAccessibilityService (auto-clicks 'Start now' fallback)..."
CURRENT="$(adb shell settings get secure enabled_accessibility_services | tr -d '\r')"
if [[ -z "$CURRENT" || "$CURRENT" == "null" ]]; then
  NEW_SERVICES="$ACC_SERVICE"
elif [[ "$CURRENT" == *"$ACC_SERVICE"* ]]; then
  NEW_SERVICES="$CURRENT"
else
  NEW_SERVICES="${CURRENT}:${ACC_SERVICE}"
fi
adb shell settings put secure enabled_accessibility_services "$NEW_SERVICES"
adb shell settings put secure accessibility_enabled 1

echo "4/4 Launching Flutter KidsTVGuard TV once in auto-cast mode..."
adb shell am start -n "$PKG/.MainActivity" --ez extra_request_cast true

echo "Done! Verify status at: http://<TV-BOX-IP>:8080/status"
