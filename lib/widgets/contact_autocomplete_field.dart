import 'package:flutter/material.dart';
import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/contact.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/access/session_manager.dart';
import '../utils/error_utils.dart';
import 'app_snackbar.dart';

class ContactAutocompleteField extends StatefulWidget {
  final Contact? initialContact;
  final String? initialText;
  final TextEditingController? controller;
  final String label;
  final String type;
  final ValueChanged<Contact?> onContactChanged;
  final ValueChanged<String>? onTextChanged;

  /// UX-1 X-04: offer «إضافة «name»» when nothing matches (needs
  /// `contacts.manage`); the new contact is created and selected in place.
  final bool allowInlineAdd;
  final bool autofocus;

  /// UX-1 X-08: inline validation message shown under the field.
  final String? errorText;

  const ContactAutocompleteField({
    super.key,
    this.initialContact,
    this.initialText,
    this.controller,
    required this.label,
    required this.type,
    required this.onContactChanged,
    this.onTextChanged,
    this.allowInlineAdd = true,
    this.autofocus = false,
    this.errorText,
  });

  @override
  State<ContactAutocompleteField> createState() =>
      _ContactAutocompleteFieldState();
}

class _ContactAutocompleteFieldState extends State<ContactAutocompleteField>
    with AutomaticKeepAliveClientMixin {
  final FocusNode _focusNode = FocusNode();
  TextEditingController? _internalController;
  Contact? _selectedContact;

  TextEditingController get _effectiveController =>
      widget.controller ??
      (_internalController ??= TextEditingController(
        text: widget.initialText ?? widget.initialContact?.name ?? '',
      ));

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocus);
    _selectedContact = widget.initialContact;
    if (widget.controller == null) {
      _internalController = TextEditingController(
        text: widget.initialText ?? widget.initialContact?.name ?? '',
      );
    } else {
      if (widget.controller!.text.isEmpty) {
        final text = widget.initialText ?? widget.initialContact?.name;
        if (text != null && text.isNotEmpty) {
          widget.controller!.text = text;
        }
      }
    }
  }

  @override
  void didUpdateWidget(covariant ContactAutocompleteField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      if (widget.controller == null && _internalController == null) {
        _internalController = TextEditingController(
          text: widget.initialText ?? widget.initialContact?.name ?? '',
        );
      }
    }

    if (oldWidget.initialContact != widget.initialContact) {
      _selectedContact = widget.initialContact;
      if (widget.initialContact != null &&
          _effectiveController.text != widget.initialContact!.name) {
        _effectiveController.text = widget.initialContact!.name;
      }
    } else if (oldWidget.initialText != widget.initialText &&
        widget.initialText != null &&
        _effectiveController.text != widget.initialText) {
      _effectiveController.text = widget.initialText!;
    }
  }

  /// Autocomplete only asks for options when the text changes; on focus
  /// with an empty field, nudge it once so the suggestions (recent /
  /// frequent) show before typing.
  void _onFocus() {
    if (!_focusNode.hasFocus) return;
    final c = _effectiveController;
    if (c.text.isNotEmpty) return;
    c.value = const TextEditingValue(
      text: ' ',
      selection: TextSelection.collapsed(offset: 1),
    );
    c.value = const TextEditingValue(
      selection: TextSelection.collapsed(offset: 0),
    );
  }

  bool get _canAdd =>
      widget.allowInlineAdd &&
      (!SessionManager.instance.isMultiUserEnabled ||
          AccessGuard.can(PermissionRegistry.contactsManage));

  Future<Iterable<Contact>> _options(String raw) async {
    final query = raw.trim();
    final db = DatabaseHelper.instance;
    if (query.isEmpty) {
      if (_selectedContact != null) return const <Contact>[];
      return db.getSuggestedContacts(type: widget.type);
    }
    // If text matches the currently selected contact name, do not show suggestions
    if (_selectedContact != null && query == _selectedContact!.name.trim()) {
      return const <Contact>[];
    }
    final found = await db.searchContacts(query, type: widget.type);
    final exact = found.any((c) => c.name.trim() == query);
    return [
      ...found,
      // Sentinel (no id): the «add new» row.
      if (_canAdd && !exact) Contact(name: query, type: widget.type),
    ];
  }

  Future<void> _addInline(String name) async {
    final l10n = AppLocalizations.of(context);
    final created = await showDialog<Contact>(
      context: context,
      builder: (_) => _QuickContactDialog(name: name, type: widget.type),
    );
    if (created == null || !mounted) return;
    try {
      final id = await DatabaseHelper.instance.insertContact(created);
      final contact = await DatabaseHelper.instance.getContactById(id);
      if (contact == null || !mounted) return;
      _select(contact);
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.show(
        context,
        ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
        severity: AppSnackBarSeverity.error,
      );
    }
  }

  void _select(Contact contact) {
    setState(() {
      _selectedContact = contact;
    });
    _effectiveController.text = contact.name;
    widget.onContactChanged(contact);
    widget.onTextChanged?.call(contact.name);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocus);
    _focusNode.dispose();
    _internalController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Autocomplete<Contact>(
      key: ValueKey(_effectiveController),
      focusNode: _focusNode,
      textEditingController: _effectiveController,
      displayStringForOption: (contact) => contact.name,
      optionsBuilder: (textEditingValue) => _options(textEditingValue.text),
      optionsViewBuilder: (context, onSelected, options) {
        final l10n = AppLocalizations.of(context);
        return Align(
          alignment: AlignmentDirectional.topStart,
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280, maxWidth: 480),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: options.length,
                itemBuilder: (context, i) {
                  final c = options.elementAt(i);
                  final isAdd = c.id == null;
                  return ListTile(
                    key: isAdd ? const ValueKey('contact_inline_add') : null,
                    leading: Icon(
                      isAdd ? Icons.person_add_alt_1 : Icons.person_outline,
                    ),
                    title: Text(isAdd ? l10n.addContactNamed(c.name) : c.name),
                    subtitle: !isAdd && (c.phone ?? '').isNotEmpty
                        ? Text(c.phone!)
                        : null,
                    onTap: () => onSelected(c),
                  );
                },
              ),
            ),
          ),
        );
      },
      onSelected: (contact) {
        if (contact.id == null) {
          _effectiveController.text = contact.name;
          _addInline(contact.name);
          return;
        }
        _select(contact);
      },
      fieldViewBuilder:
          (context, textEditingController, focusNode, onFieldSubmitted) {
            return TextFormField(
              controller: textEditingController,
              focusNode: focusNode,
              autofocus: widget.autofocus,
              decoration: InputDecoration(
                labelText: widget.label,
                errorText: widget.errorText,
              ),
              onChanged: (text) {
                if (_selectedContact != null &&
                    text.trim() != _selectedContact!.name.trim()) {
                  setState(() {
                    _selectedContact = null;
                  });
                  widget.onContactChanged(null);
                }
                widget.onTextChanged?.call(text);
              },
            );
          },
    );
  }
}

/// Minimal «new customer / supplier» form: name (prefilled) and phone.
class _QuickContactDialog extends StatefulWidget {
  const _QuickContactDialog({required this.name, required this.type});

  final String name;
  final String type;

  @override
  State<_QuickContactDialog> createState() => _QuickContactDialogState();
}

class _QuickContactDialogState extends State<_QuickContactDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.name,
  );
  final TextEditingController _phone = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  void _save() {
    final l10n = AppLocalizations.of(context);
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = l10n.contactNameRequired);
      return;
    }
    final phone = _phone.text.trim();
    Navigator.pop(
      context,
      Contact(
        name: name,
        phone: phone.isEmpty ? null : phone,
        type: widget.type,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(
        widget.type == 'supplier'
            ? l10n.newSupplierTitle
            : l10n.newCustomerTitle,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('quick_contact_name'),
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.contactNameLabel,
              errorText: _error,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('quick_contact_phone'),
            controller: _phone,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(labelText: l10n.phone),
            onSubmitted: (_) => _save(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('quick_contact_save'),
          onPressed: _save,
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
