import 'dart:async';
import 'package:flutter/material.dart';
import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/product.dart';

class ProductAutocompleteField extends StatefulWidget {
  final String label;
  final ValueChanged<Product?> onProductSelected;
  final TextEditingController? controller;
  final ValueChanged<String>? onTextChanged;

  /// UX-1 PR-02: when set and a typed name matches nothing, a «إضافة «name»
  /// كمنتج» row is offered; it should create the product (or return null
  /// when cancelled). The created product is then selected.
  final Future<Product?> Function(String name)? onCreateNamed;

  const ProductAutocompleteField({
    super.key,
    required this.label,
    required this.onProductSelected,
    this.controller,
    this.onTextChanged,
    this.onCreateNamed,
  });

  @override
  State<ProductAutocompleteField> createState() =>
      _ProductAutocompleteFieldState();
}

class _ProductAutocompleteFieldState extends State<ProductAutocompleteField> {
  final FocusNode _focusNode = FocusNode();
  TextEditingController? _internalController;
  int _requestSequence = 0;
  Timer? _debounceTimer;

  TextEditingController get _effectiveController =>
      widget.controller ?? (_internalController ??= TextEditingController());

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _internalController = TextEditingController();
    }
    _effectiveController.addListener(_onControllerTextChanged);
    _focusNode.addListener(_onFocus);
  }

  /// UX-1 I-04: Autocomplete asks for options only when the text changes;
  /// on focus with an empty field, nudge it so the most sold products show
  /// before typing.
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

  void _onControllerTextChanged() {
    widget.onTextChanged?.call(_effectiveController.text);
  }

  @override
  void didUpdateWidget(covariant ProductAutocompleteField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller?.removeListener(_onControllerTextChanged);
      _internalController?.removeListener(_onControllerTextChanged);

      if (widget.controller == null && _internalController == null) {
        _internalController = TextEditingController();
      }
      _effectiveController.addListener(_onControllerTextChanged);
    }
  }

  @override
  void deactivate() {
    _debounceTimer?.cancel();
    _requestSequence++;
    super.deactivate();
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _focusNode.removeListener(_onFocus);
    _focusNode.dispose();
    _effectiveController.removeListener(_onControllerTextChanged);
    _internalController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Autocomplete<Product>(
      key: ValueKey(_effectiveController),
      focusNode: _focusNode,
      textEditingController: _effectiveController,
      displayStringForOption: (product) => product.name,
      optionsBuilder: (textEditingValue) {
        final query = textEditingValue.text.trim();
        final currentSeq = ++_requestSequence;
        final completer = Completer<Iterable<Product>>();
        _debounceTimer?.cancel();
        _debounceTimer = Timer(const Duration(milliseconds: 250), () async {
          if (currentSeq != _requestSequence || !mounted) {
            completer.complete(const <Product>[]);
            return;
          }
          try {
            // UX-1 I-04: empty field (on focus) -> most sold products.
            final results = query.isEmpty
                ? await DatabaseHelper.instance.getFrequentProducts()
                : await DatabaseHelper.instance.searchActiveProducts(query);
            if (currentSeq != _requestSequence || !mounted) {
              completer.complete(const <Product>[]);
            } else if (results.isEmpty &&
                query.isNotEmpty &&
                widget.onCreateNamed != null) {
              // Sentinel (no id): the «add» row.
              completer.complete([Product(name: query, salePrice: 0)]);
            } else {
              completer.complete(results);
            }
          } catch (_) {
            completer.complete(const <Product>[]);
          }
        });
        return completer.future;
      },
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
                  final p = options.elementAt(i);
                  final isAdd = p.id == null;
                  return ListTile(
                    key: isAdd ? const ValueKey('product_inline_add') : null,
                    leading: isAdd ? const Icon(Icons.add_box_outlined) : null,
                    title: Text(isAdd ? l10n.addProductNamed(p.name) : p.name),
                    onTap: () => onSelected(p),
                  );
                },
              ),
            ),
          ),
        );
      },
      onSelected: (product) async {
        if (product.id == null) {
          final create = widget.onCreateNamed;
          if (create == null) return;
          final created = await create(product.name);
          if (created != null && mounted) widget.onProductSelected(created);
          return;
        }
        widget.onProductSelected(product);
      },
      fieldViewBuilder:
          (context, textEditingController, focusNode, onFieldSubmitted) {
            return TextFormField(
              controller: textEditingController,
              focusNode: focusNode,
              decoration: InputDecoration(labelText: widget.label),
              onFieldSubmitted: (value) {
                // Prevent RawAutocomplete from auto-selecting the top suggestion on submit.
                // Selection must be explicit by tapping the suggestion.
              },
            );
          },
    );
  }
}
