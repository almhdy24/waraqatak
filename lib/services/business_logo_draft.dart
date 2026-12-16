import 'dart:io';

/// Only files created by this edit can be discarded before the database write.
class BusinessLogoDraft {
  File? _pending;

  Future<String> replace(Directory directory, List<int> bytes) async {
    final next = File(
      '${directory.path}/logo_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    await next.create(exclusive: true);
    try {
      await next.writeAsBytes(bytes, flush: true);
    } catch (_) {
      await _delete(next);
      rethrow;
    }
    await discard();
    _pending = next;
    return next.path;
  }

  Future<void> discard() async {
    final file = _pending;
    _pending = null;
    if (file != null) await _delete(file);
  }

  /// Called only after the row has been written. Never delete an imported path.
  Future<void> committed(
    String? previous,
    String? current,
    Future<Directory> Function() documents,
  ) async {
    _pending = null;
    if (previous == null || previous == current) return;
    try {
      final directory = await documents();
      final old = File(previous);
      if (old.parent.path == directory.path &&
          RegExp(r'^logo_\d+\.png$').hasMatch(old.uri.pathSegments.last)) {
        await _delete(old);
      }
    } catch (_) {
      // Cleanup failure must not make a committed save appear to have failed.
    }
  }

  Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Missing or inaccessible files do not invalidate the saved logo.
    }
  }
}
