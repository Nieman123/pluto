import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'public_media_repository.dart';
import 'rentals_repository.dart';
import 'src/admin/admin_ui.dart';
import 'src/festival/replay_stream.dart';
import 'src/theme/pluto_ui.dart';

class RentalsAdminPanel extends StatefulWidget {
  const RentalsAdminPanel({super.key});
  @override
  State<RentalsAdminPanel> createState() => _RentalsAdminPanelState();
}

class _RentalsAdminPanelState extends State<RentalsAdminPanel> {
  final RentalsRepository _repository = RentalsRepository();
  final PublicMediaRepository _media = PublicMediaRepository();
  final _form = GlobalKey<FormState>();
  final _scroll = ScrollController();
  final _title = TextEditingController();
  final _description = TextEditingController();
  final _category = TextEditingController(text: 'Sound');
  final _quantity = TextEditingController(text: '1');
  final _sort = TextEditingController(text: '0');
  final _productUrl = TextEditingController();
  final _imageUrl = TextEditingController();
  final _price = TextEditingController();
  final _priceUnit = TextEditingController();
  late Future<void> _initialization;
  late final ReplayStream<List<RentalItem>> _items;
  bool _editing = false;
  String? _editingId;
  String _priceMode = 'quote';
  bool _isActive = true;
  bool _busy = false;
  String _imageStoragePath = '';
  Uint8List? _imageBytes;
  String? _imageDataUrl;

  @override
  void initState() {
    super.initState();
    _initialization = _repository.seedInitialInventory();
    _items = ReplayStream<List<RentalItem>>(_repository.watchItems());
  }

  @override
  void dispose() {
    _items.close();
    _scroll.dispose();
    for (final controller in [
      _title,
      _description,
      _category,
      _quantity,
      _sort,
      _productUrl,
      _imageUrl,
      _price,
      _priceUnit
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _message(String text) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _edit(RentalItem? item) {
    _form.currentState?.reset();
    setState(() {
      _editing = true;
      _editingId = item?.id;
      _title.text = item?.title ?? '';
      _description.text = item?.description ?? '';
      _category.text = item?.category ?? 'Sound';
      _quantity.text = '${item?.quantity ?? 1}';
      _sort.text = '${item?.sortOrder ?? 0}';
      _productUrl.text = item?.productUrl ?? '';
      _imageUrl.text = item?.imageUrl ?? '';
      _imageStoragePath = item?.imageStoragePath ?? '';
      _priceMode = item?.priceMode ?? 'quote';
      _price.text = item?.priceCents == null
          ? ''
          : (item!.priceCents! / 100).toStringAsFixed(2);
      _priceUnit.text = item?.priceUnit ?? '';
      _isActive = item?.isActive ?? true;
      _imageBytes = null;
      _imageDataUrl = null;
    });
    if (_scroll.hasClients) {
      _scroll.animateTo(0,
          duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  void _close() {
    if (!mounted) return;
    setState(() {
      _editing = false;
      _editingId = null;
    });
  }

  String? _urlValidator(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final Uri? uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !['https', 'http'].contains(uri.scheme) ||
        uri.host.isEmpty) return 'Enter a full http or https URL.';
    return null;
  }

  Future<void> _pickImage() async {
    try {
      final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['png', 'jpg', 'jpeg', 'webp'],
          withData: true);
      if (!mounted || result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null ||
          bytes.lengthInBytes > PublicMediaRepository.maxImageBytes) {
        _message('Choose an image 5 MB or smaller.');
        return;
      }
      final extension = (file.extension ?? '').toLowerCase();
      final mime = extension == 'png'
          ? 'image/png'
          : extension == 'webp'
              ? 'image/webp'
              : 'image/jpeg';
      setState(() {
        _imageBytes = bytes;
        _imageDataUrl = 'data:$mime;base64,${base64Encode(bytes)}';
      });
    } catch (_) {
      _message('Could not select a photo. Please try again.');
    }
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      final id = _editingId ?? _repository.newItemId();
      String imageUrl = _imageUrl.text.trim();
      String imageStoragePath = _imageStoragePath;
      if (_imageDataUrl != null) {
        final upload = await _media.uploadRentalImage(
            rentalId: id, dataUrl: _imageDataUrl!);
        imageUrl = upload.downloadUrl;
        imageStoragePath = upload.storagePath;
        // Keep a completed upload if saving the document needs to be retried.
        if (mounted)
          setState(() {
            _imageUrl.text = imageUrl;
            _imageStoragePath = imageStoragePath;
            _imageDataUrl = null;
            _editingId = id;
          });
      }
      await _repository.saveItem(id, <String, dynamic>{
        'title': _title.text.trim(),
        'description': _description.text.trim(),
        'category': _category.text.trim(),
        'quantity': int.parse(_quantity.text.trim()),
        'sortOrder': int.parse(_sort.text.trim()),
        'productUrl': _productUrl.text.trim(),
        'imageUrl': imageUrl,
        'imageStoragePath': imageStoragePath,
        'priceMode': _priceMode,
        'priceCents':
            _priceMode == 'price' ? rentalPriceCents(_price.text) : null,
        'priceUnit': _priceMode == 'price' ? _priceUnit.text.trim() : '',
        'isActive': _isActive,
      });
      _close();
      _message('Rental saved. Public updates can take about a minute.');
    } catch (_) {
      _message('Could not save the rental. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(RentalItem item) async {
    final confirmed = await confirmAdminDelete(
      context,
      title: 'Delete this rental?',
      body: '"${item.title}" is removed for good. To take it off the website '
          'but keep it here, edit it and turn off "Show on the website".',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await _repository.deleteItem(item.id);
      if (_editingId == item.id) _close();
      _message('Rental deleted.');
    } catch (_) {
      _message('Could not delete the rental. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(TextEditingController controller, String label,
          {String? Function(String?)? validator,
          String? helper,
          int lines = 1,
          int? maxLength,
          bool number = false}) =>
      Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: TextFormField(
              controller: controller,
              minLines: lines,
              maxLines: lines == 1 ? 1 : lines + 4,
              maxLength: maxLength,
              // The limit still applies; the counter appears only near it.
              buildCounter: (context,
                      {required currentLength,
                      required isFocused,
                      required maxLength}) =>
                  maxLength != null && currentLength > maxLength * .9
                      ? Text('$currentLength of $maxLength')
                      : null,
              keyboardType: number
                  ? const TextInputType.numberWithOptions(decimal: true)
                  : null,
              decoration: InputDecoration(labelText: label, helperText: helper),
              validator: validator));

  Widget _editor() {
    final ImageProvider? photo = _imageBytes != null
        ? MemoryImage(_imageBytes!)
        : _imageUrl.text.trim().isNotEmpty
            ? NetworkImage(_imageUrl.text.trim()) as ImageProvider
            : null;
    return Form(
      key: _form,
      child: AdminEditorCard(
        title: _editingId == null ? 'Add rental' : 'Edit rental',
        onClose: _busy ? null : _close,
        saveLabel: _busy ? 'Saving...' : 'Save rental',
        onSave: _busy ? null : _save,
        children: [
          _field(_title, 'Name',
              maxLength: 160,
              validator: (v) => v == null || v.trim().isEmpty
                  ? 'Enter an item name.'
                  : null),
          _field(_description, 'Description', lines: 3, maxLength: 2000),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                flex: 3,
                child: _field(_category, 'Category',
                    maxLength: 60,
                    validator: (v) => v == null || v.trim().isEmpty
                        ? 'Enter a category.'
                        : null)),
            const SizedBox(width: 12),
            Expanded(
                flex: 2,
                child:
                    _field(_quantity, 'Owned', number: true, validator: (v) {
                  final n = int.tryParse((v ?? '').trim());
                  return n == null || n < 1 || n > 10000
                      ? 'Enter a quantity from 1 to 10,000.'
                      : null;
                })),
          ]),
          SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Show on the website'),
              value: _isActive,
              onChanged: (v) => setState(() => _isActive = v)),
          AdminFieldGroup(title: 'Price', children: [
            DropdownButtonFormField<String>(
                initialValue: _priceMode,
                key: ValueKey('$_editingId-$_priceMode'),
                decoration: const InputDecoration(labelText: 'Pricing'),
                items: const [
                  DropdownMenuItem(
                      value: 'quote', child: Text('Contact for a quote')),
                  DropdownMenuItem(value: 'price', child: Text('Set a price'))
                ],
                onChanged: (value) =>
                    setState(() => _priceMode = value ?? 'quote')),
            if (_priceMode == 'price') ...[
              const SizedBox(height: 14),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                    child: _field(_price, 'Price (USD)',
                        number: true,
                        validator: (v) => rentalPriceCents(v ?? '') == null
                            ? 'Enter a price such as 75 or 75.50.'
                            : null)),
                const SizedBox(width: 12),
                Expanded(
                    child: _field(_priceUnit, 'Per (optional)',
                        helper: 'For example, per day', maxLength: 80)),
              ]),
            ],
          ]),
          AdminFieldGroup(title: 'Photo', children: [
            Row(children: [
              AdminThumb(icon: Icons.speaker, image: photo),
              const SizedBox(width: 14),
              Expanded(
                  child: Wrap(spacing: 4, runSpacing: 4, children: [
                ElevatedButton(
                    onPressed: _pickImage,
                    child:
                        Text(photo == null ? 'Upload photo' : 'Replace photo')),
                if (photo != null)
                  TextButton(
                      onPressed: () => setState(() {
                            _imageBytes = null;
                            _imageDataUrl = null;
                            _imageUrl.clear();
                            _imageStoragePath = '';
                          }),
                      child: const Text('Remove'))
              ])),
            ]),
            const SizedBox(height: 14),
            _field(_imageUrl, 'Or use a photo from the web (optional)',
                maxLength: 2048, validator: _urlValidator),
          ]),
          AdminFieldGroup(title: 'More', children: [
            _field(_productUrl, 'Manufacturer or product page (optional)',
                maxLength: 2048, validator: _urlValidator),
            _field(_sort, 'Order on the page',
                helper: 'Lower numbers come first.',
                number: true,
                validator: (v) => int.tryParse((v ?? '').trim()) == null
                    ? 'Enter a whole number.'
                    : null),
          ]),
        ],
      ),
    );
  }

  Widget _list() => StreamBuilder<List<RentalItem>>(
      stream: _items,
      initialData: _items.latest,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const AdminEmptyState(
              icon: Icons.error_outline,
              title: 'Rentals could not be loaded',
              body: 'Go back to Admin and open Rentals again.');
        }
        final items = snapshot.data;
        if (items == null) return const AdminLoading();
        if (items.isEmpty) {
          return const AdminEmptyState(
              icon: Icons.speaker,
              title: 'No rentals yet',
              body: 'Add your first piece of gear.');
        }
        final categories = <String, List<RentalItem>>{};
        for (final item in items) {
          categories.putIfAbsent(item.category, () => []).add(item);
        }
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final category in categories.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: AdminListCard(title: category.key, children: [
                    for (final item in category.value)
                      AdminRow(
                        leading: AdminThumb(
                            icon: Icons.speaker,
                            image: item.imageUrl.isEmpty
                                ? null
                                : NetworkImage(item.imageUrl)),
                        title: item.title,
                        pill: item.isActive
                            ? null
                            : const AdminPill.visibility(visible: false),
                        details: [
                          '${item.quantity} owned, ${item.priceMode == 'price' ? item.priceLabel : 'quote only'}'
                        ],
                        selected: _editing && _editingId == item.id,
                        onTap: () => _edit(item),
                        trailing: [
                          IconButton(
                              tooltip: 'Delete',
                              onPressed: () => _delete(item),
                              icon: const Icon(Icons.delete_outline,
                                  color: PlutoColors.muted))
                        ],
                      ),
                  ]),
                ),
            ]);
      });

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
      future: _initialization,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
              child: Padding(
            padding: const EdgeInsets.all(16),
            child: AdminEmptyState(
                icon: Icons.error_outline,
                title: 'Rentals could not be loaded',
                action: OutlinedButton(
                    onPressed: () => setState(() => _initialization =
                        _repository.seedInitialInventory()),
                    child: const Text('Try again'))),
          ));
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        return Stack(children: [
          AbsorbPointer(
              absorbing: _busy,
              child: AdminSplitView(
                  controller: _scroll,
                  header: AdminPageHeader(
                      title: 'Rentals',
                      description: 'The gear listed at pluto.events/rentals.',
                      onBack: () => context.go('/admin'),
                      actions: [
                        FilledButton.icon(
                            onPressed: () => _edit(null),
                            icon: const Icon(Icons.add),
                            label: const Text('Add rental'))
                      ]),
                  list: _list(),
                  editor: _editing ? _editor() : null)),
          if (_busy) const Center(child: CircularProgressIndicator())
        ]);
      });
}
