#!/usr/bin/env python3
"""Release artifact gate for QR scanning (docs/ANDROID_SYNC_NOTES.md "QR scanning").

Inspects the built, R8-shrunk APK itself, not only the keep rules:

  python3 tool/check_release_artifact.py APK MAPPING BADGING.txt MANIFEST_TREE.txt

* native libraries for arm64-v8a and armeabi-v7a: Flutter, the bundled ML
  Kit barcode decoder (barhopper) and CameraX's JNI helpers;
* the bundled ML Kit barcode models (no Google Play services download);
* the class names loaded by reflection (CameraX config provider and its
  metadata service, barhopper) are in the dex, and the scanner plugin,
  CameraX and ML Kit classes survived shrinking (R8 mapping);
* the camera is optional (uses-feature required=false), and the unbundled
  ML Kit (Play services download) is not used.
Fails (exit 1) on any miss. Prints sizes for the report.
"""
import sys
import zipfile

apk, mapping, badging, manifest = sys.argv[1:5]
fail = []

z = zipfile.ZipFile(apk)
names = set(z.namelist())
for abi in ("arm64-v8a", "armeabi-v7a"):
    for lib in ("libflutter.so", "libapp.so", "libbarhopper_v3.so",
                "libimage_processing_util_jni.so", "libsurface_util_jni.so"):
        path = f"lib/{abi}/{lib}"
        if path in names:
            print(f"ok   {path} {z.getinfo(path).file_size} bytes")
        else:
            fail.append(f"missing native library {path}")

models = sorted(n for n in names if n.startswith("assets/mlkit_barcode_models/") and n.endswith(".tflite"))
if models:
    for m in models:
        print(f"ok   {m} {z.getinfo(m).file_size} bytes")
else:
    fail.append("bundled ML Kit barcode models missing (assets/mlkit_barcode_models)")

dex = b"".join(z.read(n) for n in names if n.startswith("classes") and n.endswith(".dex"))
for cls in (
    "Landroidx/camera/camera2/Camera2Config$DefaultProvider;",
    "Landroidx/camera/core/impl/MetadataHolderService;",
    "Lcom/google/android/libraries/barhopper/BarhopperV3;",
    "Lcom/elmahdi/waraqatak/SyncCameraChannel;",
    "Lcom/elmahdi/waraqatak/SyncNetChannel;",
):
    if cls.encode() in dex:
        print(f"ok   dex keeps {cls}")
    else:
        fail.append(f"class loaded by name missing from dex: {cls}")

kept = {line.split(" -> ")[0] for line in open(mapping, encoding="utf-8") if " -> " in line and not line.startswith(" ")}
for cls in (
    "dev.steenbakker.mobile_scanner.MobileScannerPlugin",
    "androidx.camera.lifecycle.ProcessCameraProvider",
    # (Camera2Config itself is merged by R8; its DefaultProvider, the class
    # CameraX loads by name, is checked in the dex above.)
    "androidx.camera.core.ImageAnalysis",
    "com.google.mlkit.vision.barcode.BarcodeScanning",
    "io.flutter.plugins.imagepicker.ImagePickerPlugin",
):
    if cls in kept:
        print(f"ok   after R8: {cls}")
    else:
        fail.append(f"class removed by shrinking: {cls}")

b = open(badging, encoding="utf-8", errors="replace").read()
for feat in ("android.hardware.camera", "android.hardware.camera.autofocus"):
    if f"uses-feature-not-required: name='{feat}'" in b:
        print(f"ok   optional feature {feat}")
    else:
        fail.append(f"{feat} is not declared required=false (Play would filter devices)")
    if f"uses-feature: name='{feat}'" in b:
        fail.append(f"{feat} is required")

m = open(manifest, encoding="utf-8", errors="replace").read()
if "com.google.mlkit.vision.DEPENDENCIES" in m:
    fail.append("unbundled ML Kit model (downloaded through Play services) is declared")
else:
    print("ok   no unbundled ML Kit download declared")

import os
print(f"APK size: {os.path.getsize(apk)} bytes")
if fail:
    print("\n".join("FAIL " + f for f in fail))
    sys.exit(1)
print("release artifact check passed")
