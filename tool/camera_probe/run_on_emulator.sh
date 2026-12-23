#!/usr/bin/env bash
# Runs the camera probe (tool/camera_probe/main.dart, release build) on the
# emulator and checks its logcat lines (tag WaraqatakSync, codes only).
#   1. Camera granted: the QR image decodes (bundled ML Kit, network off)
#      and the scan screen's preview starts within 10 s of starting.
#   2. Camera denied for good: the Arabic permission panel is shown.
# Screenshots and logs go to build/camera-probe/ for the workflow artifact.
set -euo pipefail
cd "$(dirname "$0")/../.."

APK=build/app/outputs/flutter-apk/app-release.apk
PKG=com.elmahdi.waraqatak
OUT=build/camera-probe
mkdir -p "$OUT"

lines() { adb logcat -d -v epoch -s WaraqatakSync:I | sed -n 's/^ *\([0-9.]*\) .*WaraqatakSync: \(.*\)$/\1 \2/p'; }
wait_for() { # pattern seconds
  for _ in $(seq 1 "$2"); do
    if lines | awk '{print $2}' | grep -Eqx "$1"; then return 0; fi
    sleep 1
  done
  return 1
}

# Offline: proves the model needs no download, and nothing reaches any server.
adb shell svc wifi disable || true
adb shell svc data disable || true
adb shell dumpsys camera | sed -n '1,/^== Camera service events/p' | grep -E "Number of camera devices|Camera [0-9]+ facing" > "$OUT/cameras.txt" || true
echo "Emulator cameras:"; cat "$OUT/cameras.txt" || true

adb install -r "$APK"

echo "== run 1: camera granted"
adb shell pm grant "$PKG" android.permission.CAMERA
adb logcat -c
adb shell am start -W -n "$PKG/.MainActivity"
fail=0
wait_for 'camera_started|camera_error_[a-z0-9_]+' 60 || true
sleep 3
adb exec-out screencap -p > "$OUT/granted.png" || true
lines | tee "$OUT/granted.log"
python3 - "$OUT/granted.log" <<'EOF' || fail=1
import sys
rows = [l.split(maxsplit=1) for l in open(sys.argv[1]) if l.strip()]
codes = [c.strip() for _, c in rows]
t = {c.strip(): float(ts) for ts, c in rows}
ok = True
if "probe_decode_ok" not in codes:
    print("FAIL: the QR image did not decode in the release build:", [c for c in codes if c.startswith("probe_decode")]); ok = False
if "camera_started" not in codes:
    print("FAIL: the preview did not start:", [c for c in codes if c.startswith(("camera_error", "ui_"))]); ok = False
elif "ui_starting" in t:
    d = t["camera_started"] - t["ui_starting"]
    print(f"preview started {d:.1f} s after start")
    if d > 10: print("FAIL: preview took more than 10 s"); ok = False
if "perm_granted" not in codes:
    print("FAIL: permission not seen as granted"); ok = False
print("run 1:", "ok" if ok else "FAILED")
sys.exit(0 if ok else 1)
EOF

echo "== run 2: camera denied for good"
adb shell am force-stop "$PKG"
adb shell pm revoke "$PKG" android.permission.CAMERA || true
adb shell pm set-permission-flags "$PKG" android.permission.CAMERA user-fixed || echo "set-permission-flags not available"
adb logcat -c
adb shell am start -W -n "$PKG/.MainActivity"
if ! wait_for 'ui_denied|ui_permanently_denied' 20; then
  # A system dialog is up: answer it with Back (= deny).
  adb shell input keyevent KEYCODE_BACK || true
  wait_for 'ui_denied|ui_permanently_denied' 15 || true
fi
sleep 2
adb exec-out screencap -p > "$OUT/denied.png" || true
lines | tee "$OUT/denied.log"
if awk '{print $2}' "$OUT/denied.log" | grep -Eqx 'ui_denied|ui_permanently_denied'; then
  echo "run 2: ok (Arabic permission panel shown)"
else
  echo "FAIL: no permission panel after denial"; fail=1
fi
adb logcat -d > "$OUT/logcat-full.txt" || true
if grep -q "FATAL EXCEPTION" "$OUT/logcat-full.txt"; then grep -A15 "FATAL EXCEPTION" "$OUT/logcat-full.txt" | head -40; echo "FAIL: crash in logcat"; fail=1; fi
exit $fail
