import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/document.dart';
import '../models/document_status.dart';
import '../services/ui_prefs.dart';
import '../utils/error_utils.dart';
import '../widgets/app_amount_text.dart';
import '../widgets/app_design_tokens.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_search_bar.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/master_detail_layout.dart';
import '../widgets/new_document_sheet.dart';
import '../widgets/status_badge.dart';
import 'document_detail_screen.dart';
import '../widgets/responsive.dart';
import 'orders_screen.dart';

class DocumentsScreen extends StatefulWidget {
  final int refreshToken;
  const DocumentsScreen({super.key, this.refreshToken = 0});

  @override
  State<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends State<DocumentsScreen> {
  List<Document>? _documents;
  String _filterType = 'all';
  String _query = '';
  String? _error;
  bool _isLoading = false;
  int _searchVersion = 0;
  bool _onlyUnpaid = false;
  String? _status;
  DateTimeRange? _dateRange;

  /// UX-1 D-02: document shown in the detail pane (two-pane widths only).
  int? _selectedId;

  static final _numFmt = NumberFormat('#,##0.##', 'en_US');
  static final _dateFmt = DateFormat('dd/MM/yyyy', 'en_US');

  @override
  void initState() {
    super.initState();
    _restoreFiltersThenLoad();
  }

  // UX-1 D-03: the type and «unpaid» filters are remembered per user (the
  // date range is not: an old range would hide new documents).
  static const _filtersPref = 'documents_filters';
  static const _types = {
    'all',
    'invoice',
    'purchase',
    'quotation',
    'payment_receipt',
    'expense_voucher',
    'custom',
    'sales_return',
    'purchase_return',
  };

  Future<void> _restoreFiltersThenLoad() async {
    final saved = await UiPrefs.get(_filtersPref);
    final parts = saved?.split('|');
    if (mounted && parts != null && parts.length >= 2) {
      if (_types.contains(parts[0])) _filterType = parts[0];
      _onlyUnpaid = parts[1] == '1';
      if (parts.length >= 3 && _statuses.contains(parts[2])) {
        _status = parts[2];
      }
    }
    if (mounted) _load();
  }

  static const _statuses = [
    DocumentStatus.draft,
    DocumentStatus.issued,
    DocumentStatus.partiallyPaid,
    DocumentStatus.paid,
    DocumentStatus.cancelled,
  ];

  void _saveFilters() => UiPrefs.set(
    _filtersPref,
    '$_filterType|${_onlyUnpaid ? 1 : 0}|${_status ?? ''}',
  );

  Future<void> _pickStatus(AppLocalizations l10n) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final s in _statuses)
              ListTile(
                key: ValueKey('documents_status_$s'),
                title: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: StatusBadge(status: s),
                ),
                onTap: () => Navigator.pop(ctx, s),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _status = picked);
    _saveFilters();
    _load();
  }

  static String _statusLabel(AppLocalizations l10n, String s) => switch (s) {
    DocumentStatus.draft => l10n.statusDraft,
    DocumentStatus.issued => l10n.statusIssued,
    DocumentStatus.partiallyPaid => l10n.statusPartiallyPaid,
    DocumentStatus.paid => l10n.statusPaid,
    DocumentStatus.cancelled => l10n.statusCancelled,
    _ => s,
  };

  @override
  void didUpdateWidget(covariant DocumentsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshToken != widget.refreshToken) _load();
  }

  /// S4-01 (F-10): page size of the documents list.
  static const int pageSize = 50;
  bool _hasMore = false;
  bool _loadingMore = false;

  Future<List<Document>> _page(int offset) =>
      DatabaseHelper.instance.getDocumentsPage(
        type: _filterType == 'all' ? null : _filterType,
        query: _query,
        onlyUnpaid: _onlyUnpaid,
        status: _status,
        from: _dateRange?.start,
        to: _dateRange?.end,
        limit: pageSize,
        offset: offset,
      );

  Future<void> _load() async {
    final currentVersion = ++_searchVersion;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final docs = await _page(0);
      if (!mounted || currentVersion != _searchVersion) return;
      setState(() {
        _documents = docs;
        _hasMore = docs.length == pageSize;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || currentVersion != _searchVersion) return;
      setState(() {
        _isLoading = false;
        if (_documents == null) {
          _error = e.toString();
        }
      });
      if (_documents != null && mounted) {
        final l10n = AppLocalizations.of(context);
        AppSnackBar.show(
          context,
          ErrorUtils.toFriendlyMessage(e, l10n),
          severity: AppSnackBarSeverity.error,
        );
      }
    }
  }

  Future<void> _loadMore() async {
    if (!_hasMore || _loadingMore || _documents == null) return;
    final version = _searchVersion;
    setState(() => _loadingMore = true);
    try {
      final more = await _page(_documents!.length);
      if (!mounted || version != _searchVersion) return;
      setState(() {
        _documents = [..._documents!, ...more];
        _hasMore = more.length == pageSize;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      AppSnackBar.show(
        context,
        ErrorUtils.toFriendlyMessage(e, AppLocalizations.of(context)),
        severity: AppSnackBarSeverity.error,
      );
    }
  }

  Future<void> _pickDateRange(BuildContext context) async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 2),
      initialDateRange: _dateRange,
    );
    if (picked != null) {
      setState(() => _dateRange = picked);
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.documents),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: l10n.ordersTitle,
            icon: const Icon(Icons.assignment_outlined),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const OrdersScreen()),
            ),
          ),
        ],
      ),
      // UX-1 D-01: create from the Documents tab too (same filtered choices
      // as Home, invoice included).
      floatingActionButton: NewDocumentSheet.canCreateAny
          ? FloatingActionButton.extended(
              key: const ValueKey('documents_new_fab'),
              heroTag: 'fab_documents_new',
              onPressed: () => NewDocumentSheet.show(
                context,
                includeInvoice: true,
                open: (screen) async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => screen),
                  );
                  if (mounted) _load();
                },
              ),
              icon: const Icon(Icons.add),
              label: Text(l10n.newDocumentAction),
            )
          : null,
      body: MasterDetailLayout(
        detail: _selectedId == null
            ? null
            : DocumentDetailScreen(
                key: ValueKey('doc_pane_$_selectedId'),
                documentId: _selectedId!,
                onClose: () {
                  setState(() => _selectedId = null);
                  _load();
                },
                onChanged: _load,
              ),
        placeholder: AppEmptyState(
          icon: Icons.description_outlined,
          title: l10n.selectDocumentToView,
        ),
        masterBuilder: (context, twoPane) => ResponsiveCenter(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: AppSearchBar(
                  hintText: '${l10n.search}...',
                  onChanged: (v) {
                    _query = v;
                    _load();
                  },
                  onClear: () {
                    _query = '';
                    _load();
                  },
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                child: Row(
                  children: [
                    _chip('all', l10n.all),
                    _chip('invoice', l10n.invoice),
                    _chip('purchase', l10n.purchase),
                    _chip('quotation', l10n.quotation),
                    _chip('payment_receipt', l10n.paymentReceipt),
                    _chip('expense_voucher', l10n.expenseVoucher),
                    _chip('custom', l10n.customDocument),
                    _chip('sales_return', l10n.salesReturn),
                    _chip('purchase_return', l10n.purchaseReturn),
                    const SizedBox(width: 8),
                    FilterChip(
                      avatar: const Icon(Icons.money_off, size: 16),
                      label: Text(l10n.unpaidStatus),
                      selected: _onlyUnpaid,
                      onSelected: (selected) {
                        setState(() => _onlyUnpaid = selected);
                        _saveFilters();
                        _load();
                      },
                    ),
                    const SizedBox(width: 8),
                    // UX-1 D-03: one status at a time; tap again to clear.
                    FilterChip(
                      key: const ValueKey('documents_status_chip'),
                      avatar: const Icon(Icons.flag_outlined, size: 16),
                      label: Text(
                        _status == null
                            ? l10n.status
                            : _statusLabel(l10n, _status!),
                      ),
                      selected: _status != null,
                      onSelected: (_) {
                        if (_status != null) {
                          setState(() => _status = null);
                          _saveFilters();
                          _load();
                        } else {
                          _pickStatus(l10n);
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    FilterChip(
                      avatar: const Icon(
                        Icons.calendar_today_outlined,
                        size: 16,
                      ),
                      label: Text(
                        _dateRange == null
                            ? l10n.date
                            : '${_dateFmt.format(_dateRange!.start)} - ${_dateFmt.format(_dateRange!.end)}',
                      ),
                      selected: _dateRange != null,
                      onSelected: (_) async {
                        if (_dateRange != null) {
                          setState(() => _dateRange = null);
                          _load();
                        } else {
                          await _pickDateRange(context);
                        }
                      },
                    ),
                  ],
                ),
              ),
              if (_isLoading && _documents != null)
                const LinearProgressIndicator(minHeight: 2),
              const SizedBox(height: 4),
              Expanded(child: _buildList(l10n, theme, twoPane)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildList(AppLocalizations l10n, ThemeData theme, bool twoPane) {
    if (_error != null && _documents == null) {
      return AppErrorState(
        message: ErrorUtils.toFriendlyMessage(_error!, l10n),
        onRetry: _load,
      );
    }

    if (_documents == null) {
      return const AppLoadingView();
    }

    final rawDocs = _documents!;
    final docs = rawDocs.where((doc) {
      if (_onlyUnpaid) {
        final canBeUnpaid = doc.type == 'invoice' || doc.type == 'purchase';
        if (!canBeUnpaid ||
            doc.remaining <= 0 ||
            doc.status == DocumentStatus.paid ||
            doc.status == DocumentStatus.cancelled) {
          return false;
        }
      }
      if (_dateRange != null) {
        final start = DateTime(
          _dateRange!.start.year,
          _dateRange!.start.month,
          _dateRange!.start.day,
        );
        final end = DateTime(
          _dateRange!.end.year,
          _dateRange!.end.month,
          _dateRange!.end.day,
          23,
          59,
          59,
          999,
        );
        if (doc.date.isBefore(start) || doc.date.isAfter(end)) {
          return false;
        }
      }
      return true;
    }).toList();
    if (docs.isEmpty) {
      if (_query.isNotEmpty) {
        return AppEmptyState(
          icon: Icons.search_off_rounded,
          title: l10n.noSearchResults,
          description: l10n.noSearchResultsHint,
        );
      }
      return AppEmptyState(
        icon: Icons.description_outlined,
        title: l10n.noDocumentsTitle,
        description: l10n.noDocumentsHint,
      );
    }

    return ListView.builder(
      itemCount: docs.length + (_hasMore ? 1 : 0),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 88),
      itemBuilder: (ctx, i) {
        if (i >= docs.length) {
          // S4-01: next page when the end of the list is reached.
          WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        final doc = docs[i];
        final showRemaining =
            (doc.type == 'invoice' || doc.type == 'purchase') &&
            doc.status != DocumentStatus.paid &&
            doc.status != DocumentStatus.cancelled &&
            doc.remaining > 0;

        final isSelected = twoPane && doc.id == _selectedId;
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          elevation: 0,
          color: isSelected ? theme.colorScheme.secondaryContainer : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppDesignTokens.cardRadius),
            side: BorderSide(
              color: isSelected
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppDesignTokens.cardRadius),
            onTap: () async {
              if (twoPane) {
                setState(() => _selectedId = doc.id);
                return;
              }
              await Navigator.push(
                ctx,
                MaterialPageRoute(
                  builder: (_) => DocumentDetailScreen(documentId: doc.id!),
                ),
              );
              _load();
            },
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer.withValues(
                            alpha: 0.6,
                          ),
                          borderRadius: BorderRadius.circular(
                            AppDesignTokens.smallRadius,
                          ),
                        ),
                        child: Icon(
                          _iconFor(doc.type),
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              doc.documentNumber,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                              ),
                            ),
                            if (doc.recipientName != null &&
                                doc.recipientName!.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  doc.recipientName!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          AppAmountText(
                            amount: doc.total,
                            currencySymbol: doc.currencySymbol,
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                          const SizedBox(height: 4),
                          StatusBadge(status: doc.status),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Divider(height: 1, thickness: 0.5),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(
                        Icons.calendar_today_outlined,
                        size: 13,
                        color: theme.colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.7,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _dateFmt.format(doc.date),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Narrow list pane / large text: scale the amount
                      // down rather than overflow or cut it (X-02).
                      Expanded(
                        child: showRemaining
                            ? Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    '${l10n.remaining}: ${_numFmt.format(doc.remaining)} ${doc.currencySymbol}',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.error,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _chip(String type, String label) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: FilterChip(
        label: Text(label),
        selected: _filterType == type,
        onSelected: (_) {
          setState(() => _filterType = type);
          _saveFilters();
          _load();
        },
      ),
    );
  }

  IconData _iconFor(String type) {
    return switch (type) {
      'invoice' => Icons.receipt_long_rounded,
      'purchase' => Icons.shopping_cart_outlined,
      'quotation' => Icons.request_quote_rounded,
      'payment_receipt' => Icons.call_received_rounded,
      'expense_voucher' => Icons.money_off_rounded,
      'custom' => Icons.description_rounded,
      'sales_return' => Icons.assignment_return_rounded,
      'purchase_return' => Icons.assignment_return_outlined,
      _ => Icons.description_rounded,
    };
  }
}
