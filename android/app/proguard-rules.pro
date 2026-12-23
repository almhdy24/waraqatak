# Device sync (docs/ANDROID_SYNC_NOTES.md): the method channel handler for
# NSD discovery, network state and FLAG_SECURE is kept by name, so the
# release check (tool/check_release_shrink.sh) can prove it survived R8.
-keep class com.elmahdi.waraqatak.SyncNetChannel { *; }
-keep class com.elmahdi.waraqatak.SyncCameraChannel { *; }
