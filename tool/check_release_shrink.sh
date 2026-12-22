#!/usr/bin/env bash
# Release-build safety checks (device sync, docs/ANDROID_SYNC_NOTES.md).
#
#   tool/check_release_shrink.sh                after `flutter build apk --release`
#   tool/check_release_shrink.sh --permissions  prints the merged permissions
#
# 1. R8 ran (mapping.txt exists) and every plugin class that Flutter
#    registers (GeneratedPluginRegistrant: cryptography_flutter,
#    flutter_secure_storage, mobile_scanner, sqflite, ...) plus the app's
#    own sync channel is still in the shrunk code (a "<class> ->" line in
#    the mapping). A plugin stripped or broken by shrinking fails here.
# 2. --permissions: the merged manifest of the release APK holds the two
#    permissions sync adds and none it must not (ACCESS_LOCAL_NETWORK only
#    from targetSdk 37; NEARBY_WIFI_DEVICES never needed).
set -euo pipefail
cd "$(dirname "$0")/.."

APK=build/app/outputs/flutter-apk/app-release.apk

if [ "${1:-}" = "--permissions" ]; then
  AAPT2=$(ls -d "$ANDROID_HOME"/build-tools/*/aapt2 | sort -V | tail -1)
  perms=$("$AAPT2" dump permissions "$APK" | sed -n "s/.*name='\([^']*\)'.*/\1/p" | sort -u)
  echo "Merged release permissions:"
  echo "$perms" | sed 's/^/  /'
  fail=0
  for need in android.permission.ACCESS_NETWORK_STATE android.permission.CHANGE_WIFI_MULTICAST_STATE \
              android.permission.INTERNET android.permission.CAMERA; do
    echo "$perms" | grep -qx "$need" || { echo "MISSING: $need"; fail=1; }
  done
  for never in android.permission.ACCESS_LOCAL_NETWORK android.permission.NEARBY_WIFI_DEVICES \
               android.permission.ACCESS_FINE_LOCATION android.permission.FOREGROUND_SERVICE; do
    if echo "$perms" | grep -qx "$never"; then echo "UNEXPECTED: $never"; fail=1; fi
  done
  exit $fail
fi

MAPPING=build/app/outputs/mapping/release/mapping.txt
REG=android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java
[ -f "$APK" ] || { echo "no release APK at $APK"; exit 1; }
[ -s "$MAPPING" ] || { echo "no R8 mapping: release build was not shrunk"; exit 1; }
[ -f "$REG" ] || { echo "no GeneratedPluginRegistrant"; exit 1; }

classes=$(grep -o 'new [a-zA-Z0-9_.]*()' "$REG" | sed 's/^new //; s/()$//' | sort -u)
classes="$classes
com.elmahdi.waraqatak.SyncNetChannel
com.elmahdi.waraqatak.MainActivity"
fail=0
count=0
for c in $classes; do
  count=$((count + 1))
  if grep -q "^$c -> " "$MAPPING"; then
    echo "kept: $c"
  else
    echo "MISSING after shrinking: $c"
    fail=1
  fi
done
for must in cryptography_flutter fluttersecurestorage mobile_scanner sqflite; do
  echo "$classes" | grep -qi "$must" || { echo "plugin not registered: $must"; fail=1; }
done
echo "$count classes checked"
exit $fail
