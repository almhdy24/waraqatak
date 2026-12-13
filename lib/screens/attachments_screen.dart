import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../localization/app_localizations.dart';
import '../services/attachment_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S4-07: files attached to one document (rules in [AttachmentService]).
class AttachmentsScreen extends StatefulWidget {
  const AttachmentsScreen({super.key, required this.documentId});
  final int documentId;

  @override
  State<AttachmentsScreen> createState() => _AttachmentsScreenState();
}

class _AttachmentsScreenState extends State<AttachmentsScreen> {
  List<DocumentAttachment> _rows = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _msg(Object e) {
    final l10n = AppLocalizations.of(context);
    return e is AttachmentException
        ? l10n.attachmentErrorMessage(e.code)
        : ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await AttachmentService.list(widget.documentId);
      if (!mounted) return;
      setState(() {
        _rows = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _msg(e);
      });
    }
  }

  Future<void> _run(Future<void> Function() body) async {
    try {
      await body();
    } catch (e) {
      if (mounted) {
        AppSnackBar.show(context, _msg(e), severity: AppSnackBarSeverity.error);
      }
    }
    await _load();
  }

  Future<void> _add() async {
    final f = await FilePicker.pickFile(type: FileType.any);
    if (f == null) return;
    final bytes = await f.readAsBytes();
    await _run(() => AttachmentService.add(widget.documentId, f.name, bytes));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: AttachmentsScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.attachmentsTitle)),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _add,
          icon: const Icon(Icons.attach_file),
          label: Text(l10n.addAttachment),
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : _rows.isEmpty
              ? AppEmptyState(
                  icon: Icons.attach_file,
                  title: l10n.noAttachments,
                  actionLabel: l10n.addAttachment,
                  onAction: _add,
                )
              : ListView(
                  children: [
                    for (final a in _rows)
                      ListTile(
                        leading: const Icon(Icons.insert_drive_file_outlined),
                        title: Text(a.fileName),
                        subtitle: Text(FormatUtils.formatDate(a.createdAt)),
                        onTap: () => _run(() async {
                          final f = await AttachmentService.fileOf(a);
                          if (f == null) {
                            throw const AttachmentException(
                              AttachmentException.notFound,
                            );
                          }
                          await SharePlus.instance.share(
                            ShareParams(files: [XFile(f.path)]),
                          );
                        }),
                        trailing: IconButton(
                          tooltip: l10n.removeAttachment,
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () =>
                              _run(() => AttachmentService.remove(a.id)),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
