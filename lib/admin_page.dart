import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'festival_admin_panel.dart';
import 'links_repository.dart';
import 'public_media_repository.dart';
import 'rentals_admin_panel.dart';
import 'src/admin/admin_ui.dart';
import 'src/background/pluto_background.dart';
import 'src/festival/replay_stream.dart';
import 'src/html_open_link.dart';
import 'src/native_environment.dart';
import 'src/nav_bar/nav_bar.dart';
import 'src/theme/pluto_ui.dart';
import 'user_profile_repository.dart';

enum AdminSection {
  festivals,
  events,
  rentals,
  rewards,
  links,
}

extension AdminSectionX on AdminSection {
  String get label {
    switch (this) {
      case AdminSection.festivals:
        return 'Festivals';
      case AdminSection.events:
        return 'Events';
      case AdminSection.rentals:
        return 'Rentals';
      case AdminSection.rewards:
        return 'Rewards';
      case AdminSection.links:
        return 'Links';
    }
  }

  String get routePath {
    switch (this) {
      case AdminSection.festivals:
        return '/admin/festivals';
      case AdminSection.events:
        return '/admin/events';
      case AdminSection.rentals:
        return '/admin/rentals';
      case AdminSection.rewards:
        return '/admin/rewards';
      case AdminSection.links:
        return '/admin/links';
    }
  }

  String get description {
    switch (this) {
      case AdminSection.festivals:
        return 'Lineups, schedules, maps, updates and who can see them.';
      case AdminSection.events:
        return 'Event pages, tickets, orders and door check-in.';
      case AdminSection.rentals:
        return 'Equipment, quantities, photos and pricing.';
      case AdminSection.rewards:
        return 'Reward shop items and the QR codes that award points.';
      case AdminSection.links:
        return 'The buttons and sections on the links page.';
    }
  }

  IconData get icon {
    switch (this) {
      case AdminSection.festivals:
        return Icons.festival;
      case AdminSection.events:
        return Icons.event;
      case AdminSection.rentals:
        return Icons.speaker;
      case AdminSection.rewards:
        return Icons.redeem;
      case AdminSection.links:
        return Icons.link;
    }
  }
}

/// Which form is open. Only one at a time.
enum _AdminEditor { reward, eventQr, link }

/// The three jobs on the Rewards page.
enum _RewardsView { shop, qrCodes, claims }

class AdminPage extends StatefulWidget {
  const AdminPage({
    Key? key,
    this.section,
  }) : super(key: key);

  final AdminSection? section;

  @override
  State<AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends State<AdminPage> {
  final LinksRepository _linksRepository = LinksRepository();
  final UserProfileRepository _profileRepository = UserProfileRepository();
  final PublicMediaRepository _publicMediaRepository = PublicMediaRepository();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  // Replayed so the list keeps its rows when a form opens or closes beside it.
  final List<ReplayStream<Object?>> _replays = <ReplayStream<Object?>>[];
  late final ReplayStream<List<RewardItem>> _rewardItems =
      _replay(_watchRewardItems());
  late final ReplayStream<List<LinksPageItem>> _linkItems =
      _replay(_linksRepository.watchItems(onlyActive: false));
  late final ReplayStream<List<EventQrCode>> _eventQrCodes =
      _replay(_watchEventQrCodes());
  late final ReplayStream<List<EventQrClaimRecord>> _eventQrClaims =
      _replay(_profileRepository.watchRecentEventQrClaims());

  ReplayStream<T> _replay<T>(Stream<T> source) {
    final ReplayStream<T> stream = ReplayStream<T>(source);
    _replays.add(stream);
    return stream;
  }

  final TextEditingController _rewardNameController = TextEditingController();
  final TextEditingController _rewardDescriptionController =
      TextEditingController();
  final TextEditingController _rewardPointsCostController =
      TextEditingController(text: '100');
  final TextEditingController _rewardInventoryController =
      TextEditingController();
  final TextEditingController _rewardCategoryController =
      TextEditingController();
  final TextEditingController _eventQrNameController = TextEditingController();
  final TextEditingController _eventQrCodeController = TextEditingController();
  final TextEditingController _eventQrPointsController =
      TextEditingController(text: '50');
  final TextEditingController _eventQrNotesController = TextEditingController();
  final TextEditingController _linkTitleController = TextEditingController();
  final TextEditingController _linkUrlController = TextEditingController();
  final TextEditingController _linkSectionHeadingController =
      TextEditingController();
  final TextEditingController _linkSectionOrderController =
      TextEditingController(text: '0');
  final TextEditingController _linkSortOrderController =
      TextEditingController(text: '0');
  final TextEditingController _linkImageUrlController = TextEditingController();

  String? _editingRewardId;
  String _rewardImageDataUrl = '';
  bool _rewardIsActive = true;
  bool _isSavingReward = false;
  String? _editingEventQrId;
  bool _eventQrIsActive = true;
  bool _eventQrTicketRequired = true;
  String _eventQrTicketingEventId = '';
  Future<List<_TicketedEventOption>>? _ticketedEvents;
  bool _isSavingEventQr = false;
  String? _editingLinkItemId;
  String _linkImageDataUrl = '';
  String _linkImageStoragePath = '';
  bool _linkImageUploadPending = false;
  String _linkAssetImagePath = '';
  int _linkIconCodePoint = Icons.link.codePoint;
  bool _linkIsActive = true;
  bool _linkIsImageCircular = false;
  bool _isSavingLinkItem = false;
  _AdminEditor? _editor;
  _RewardsView _rewardsView = _RewardsView.shop;

  @override
  void initState() {
    super.initState();
    _eventQrCodeController.text = _generateEventQrCodeValue();
  }

  @override
  void dispose() {
    for (final ReplayStream<Object?> stream in _replays) {
      stream.close();
    }
    _rewardNameController.dispose();
    _rewardDescriptionController.dispose();
    _rewardPointsCostController.dispose();
    _rewardInventoryController.dispose();
    _rewardCategoryController.dispose();
    _eventQrNameController.dispose();
    _eventQrCodeController.dispose();
    _eventQrPointsController.dispose();
    _eventQrNotesController.dispose();
    _linkTitleController.dispose();
    _linkUrlController.dispose();
    _linkSectionHeadingController.dispose();
    _linkSectionOrderController.dispose();
    _linkSortOrderController.dispose();
    _linkImageUrlController.dispose();
    super.dispose();
  }

  /// Confirms what just happened, or says what to fix.
  void _say(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _closeEditor() => setState(() => _editor = null);

  Widget _field(
    TextEditingController controller,
    String label, {
    String? helper,
    int lines = 1,
    bool number = false,
    TextInputType? keyboardType,
    ValueChanged<String>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextField(
        controller: controller,
        minLines: lines,
        maxLines: lines == 1 ? 1 : lines + 3,
        keyboardType: number ? TextInputType.number : keyboardType,
        onChanged: onChanged,
        decoration: InputDecoration(labelText: label, helperText: helper),
      ),
    );
  }

  Widget _switch({
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: subtitle == null
          ? null
          : Text(subtitle, style: const TextStyle(color: PlutoColors.muted)),
      value: value,
      onChanged: onChanged,
    );
  }

  Stream<List<RewardItem>> _watchRewardItems() {
    return _firestore.collection('rewardItems').snapshots().map(
      (QuerySnapshot<Map<String, dynamic>> snapshot) {
        final List<RewardItem> rewards =
            snapshot.docs.map(RewardItem.fromSnapshot).toList();
        rewards.sort((RewardItem a, RewardItem b) {
          if (a.isActive != b.isActive) {
            return a.isActive ? -1 : 1;
          }

          final int byCost = a.pointsCost.compareTo(b.pointsCost);
          if (byCost != 0) {
            return byCost;
          }

          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        return rewards;
      },
    );
  }

  Future<void> _pickRewardImage() async {
    final FilePickerResult? result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: <String>['png', 'jpg', 'jpeg', 'webp'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) {
      return;
    }

    final PlatformFile file = result.files.first;
    final Uint8List? fileBytes = file.bytes;
    if (fileBytes == null) {
      setState(() {
        _say('That image could not be read. Try another file.');
      });
      return;
    }

    if (fileBytes.lengthInBytes > 900000) {
      setState(() {
        _say('Reward images must be 900 KB or smaller.');
      });
      return;
    }

    final String mimeType = _mimeTypeForExtension(file.extension ?? '');
    setState(() {
      _rewardImageDataUrl = encodeDataUrl(bytes: fileBytes, mimeType: mimeType);
      _say('Image added. Save the reward to keep it.');
    });
  }

  Future<void> _saveRewardItem() async {
    final String rewardName = _rewardNameController.text.trim();
    if (rewardName.isEmpty) {
      setState(() {
        _say('Give the reward a name.');
      });
      return;
    }

    final int? pointsCost =
        int.tryParse(_rewardPointsCostController.text.trim());
    if (pointsCost == null || pointsCost <= 0) {
      setState(() {
        _say('The cost must be a whole number above 0.');
      });
      return;
    }

    final String inventoryText = _rewardInventoryController.text.trim();
    int? inventory;
    if (inventoryText.isNotEmpty) {
      inventory = int.tryParse(inventoryText);
      if (inventory == null || inventory < 0) {
        setState(() {
          _say('Stock must be 0 or more, or blank for unlimited.');
        });
        return;
      }
    }

    setState(() {
      _isSavingReward = true;
    });

    try {
      final DocumentReference<Map<String, dynamic>> rewardDoc =
          (_editingRewardId == null || _editingRewardId!.isEmpty)
              ? _firestore.collection('rewardItems').doc()
              : _firestore.collection('rewardItems').doc(_editingRewardId);
      final DocumentSnapshot<Map<String, dynamic>> existingSnapshot =
          await rewardDoc.get();

      final Map<String, dynamic> payload = <String, dynamic>{
        'name': rewardName,
        'description': _rewardDescriptionController.text.trim(),
        'pointsCost': pointsCost,
        'isActive': _rewardIsActive,
        'category': _rewardCategoryController.text.trim(),
        'imageDataUrl': _rewardImageDataUrl,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      if (inventory == null) {
        payload['inventory'] = FieldValue.delete();
      } else {
        payload['inventory'] = inventory;
      }

      if (!existingSnapshot.exists) {
        payload['createdAt'] = FieldValue.serverTimestamp();
      }

      await rewardDoc.set(payload, SetOptions(merge: true));

      if (!mounted) {
        return;
      }
      setState(() {
        _editingRewardId = null;
        _editor = null;
        _say('Reward saved.');
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _say('Could not save the reward: $error');
      });
    } finally {
      if (mounted) {
        setState(() {
          _isSavingReward = false;
        });
      }
    }
  }

  Future<void> _deleteRewardItem(RewardItem rewardItem) async {
    final bool shouldDelete = await confirmAdminDelete(
      context,
      title: 'Delete this reward?',
      body: '"${rewardItem.name}" leaves the reward shop. Past redemptions stay in '
          "members' history.",
    );
    if (!shouldDelete) {
      return;
    }

    try {
      await _firestore.collection('rewardItems').doc(rewardItem.id).delete();
      if (!mounted) {
        return;
      }

      setState(() {
        if (_editingRewardId == rewardItem.id) {
          _editingRewardId = null;
          _editor = null;
        }
        _say('Reward deleted.');
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _say('Could not delete the reward: $error');
      });
    }
  }

  void _editRewardItem(RewardItem rewardItem) {
    setState(() {
      _editor = _AdminEditor.reward;
      _editingRewardId = rewardItem.id;
      _rewardNameController.text = rewardItem.name;
      _rewardDescriptionController.text = rewardItem.description;
      _rewardPointsCostController.text = rewardItem.pointsCost.toString();
      _rewardInventoryController.text = rewardItem.inventory?.toString() ?? '';
      _rewardCategoryController.text = rewardItem.category;
      _rewardIsActive = rewardItem.isActive;
      _rewardImageDataUrl = rewardItem.imageDataUrl;
    });
  }

  void _startNewRewardItem() {
    setState(() {
      _editor = _AdminEditor.reward;
      _editingRewardId = null;
      _rewardNameController.clear();
      _rewardDescriptionController.clear();
      _rewardPointsCostController.text = '100';
      _rewardInventoryController.clear();
      _rewardCategoryController.clear();
      _rewardIsActive = true;
      _rewardImageDataUrl = '';
    });
  }

  Future<void> _pickLinkImage() async {
    final FilePickerResult? result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: <String>['png', 'jpg', 'jpeg', 'webp'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) {
      return;
    }

    final PlatformFile file = result.files.first;
    final Uint8List? fileBytes = file.bytes;
    if (fileBytes == null) {
      setState(() {
        _say('That image could not be read. Try another file.');
      });
      return;
    }

    if (fileBytes.lengthInBytes > PublicMediaRepository.maxImageBytes) {
      setState(() {
        _say('Link images must be 5 MB or smaller.');
      });
      return;
    }

    final String mimeType = _mimeTypeForExtension(file.extension ?? '');
    setState(() {
      _linkImageDataUrl = encodeDataUrl(bytes: fileBytes, mimeType: mimeType);
      _linkImageUrlController.clear();
      _linkAssetImagePath = '';
      _linkImageUploadPending = true;
      _say('Image added. Save the link to keep it.');
    });
  }

  Future<void> _saveLinkItem() async {
    final String title = _linkTitleController.text.trim();
    final String url = _linkUrlController.text.trim();
    if (title.isEmpty) {
      setState(() {
        _say('Give the link a title.');
      });
      return;
    }
    if (url.isEmpty) {
      setState(() {
        _say('Add the web address this link opens.');
      });
      return;
    }

    final int? sectionOrder =
        int.tryParse(_linkSectionOrderController.text.trim());
    if (sectionOrder == null) {
      setState(() {
        _say('Section order must be a number.');
      });
      return;
    }

    final int? sortOrder = int.tryParse(_linkSortOrderController.text.trim());
    if (sortOrder == null) {
      setState(() {
        _say('Link order must be a number.');
      });
      return;
    }

    setState(() {
      _isSavingLinkItem = true;
    });

    try {
      final String documentId =
          _editingLinkItemId ?? _linksRepository.newItemId();
      String imageDataUrl = _linkImageDataUrl;
      String imageUrl = _linkImageUrlController.text.trim();
      String imageStoragePath = _linkImageStoragePath;
      if (_linkImageUploadPending) {
        final PublicMediaUpload upload =
            await _publicMediaRepository.uploadLinkImage(
          linkId: documentId,
          dataUrl: _linkImageDataUrl,
        );
        imageDataUrl = '';
        imageUrl = upload.downloadUrl;
        imageStoragePath = upload.storagePath;
      }

      await _linksRepository.saveItem(
        id: documentId,
        title: title,
        url: url,
        sectionHeading: _linkSectionHeadingController.text.trim(),
        sectionOrder: sectionOrder,
        sortOrder: sortOrder,
        isActive: _linkIsActive,
        isImageCircular: _linkIsImageCircular,
        imageDataUrl: imageDataUrl,
        imageUrl: imageUrl,
        imageStoragePath: imageStoragePath,
        assetImagePath: _linkAssetImagePath,
        iconCodePoint: _linkIconCodePoint,
      );

      if (!mounted) {
        return;
      }
      setState(() {
        _editingLinkItemId = null;
        _editor = null;
        _linkImageDataUrl = imageDataUrl;
        _linkImageUrlController.text = imageUrl;
        _linkImageStoragePath = imageStoragePath;
        _linkImageUploadPending = false;
        _say('Link saved.');
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _say('Could not save the link: $error');
      });
    } finally {
      if (mounted) {
        setState(() {
          _isSavingLinkItem = false;
        });
      }
    }
  }

  Future<void> _deleteLinkItem(LinksPageItem item) async {
    final bool shouldDelete = await confirmAdminDelete(
      context,
      title: 'Delete this link?',
      body: '"${item.title}" is removed from the links page. To keep it for later, '
          'edit it and turn off "Show on the links page" instead.',
    );
    if (!shouldDelete) {
      return;
    }

    try {
      await _linksRepository.deleteItem(item);
      if (!mounted) {
        return;
      }
      setState(() {
        if (_editingLinkItemId == item.id) {
          _editingLinkItemId = null;
          _editor = null;
        }
        _say('Link deleted.');
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _say('Could not delete the link: $error');
      });
    }
  }

  void _editLinkItem(LinksPageItem item) {
    setState(() {
      _editor = _AdminEditor.link;
      _editingLinkItemId = item.id;
      _linkTitleController.text = item.title;
      _linkUrlController.text = item.url;
      _linkSectionHeadingController.text = item.sectionHeading;
      _linkSectionOrderController.text = item.sectionOrder.toString();
      _linkSortOrderController.text = item.sortOrder.toString();
      _linkImageUrlController.text = item.imageUrl;
      _linkImageDataUrl = item.imageDataUrl;
      _linkImageStoragePath = item.imageStoragePath;
      _linkImageUploadPending = false;
      _linkAssetImagePath = item.assetImagePath;
      _linkIconCodePoint = item.iconCodePoint;
      _linkIsActive = item.isActive;
      _linkIsImageCircular = item.isImageCircular;
    });
  }

  void _startNewLinkItem() {
    setState(() {
      _editor = _AdminEditor.link;
      _editingLinkItemId = null;
      _linkTitleController.clear();
      _linkUrlController.clear();
      _linkSectionHeadingController.clear();
      _linkSectionOrderController.text = '0';
      _linkSortOrderController.text = '0';
      _linkImageUrlController.clear();
      _linkImageDataUrl = '';
      _linkImageStoragePath = '';
      _linkImageUploadPending = false;
      _linkAssetImagePath = '';
      _linkIconCodePoint = Icons.link.codePoint;
      _linkIsActive = true;
      _linkIsImageCircular = false;
    });
  }

  String _generateEventQrCodeValue() {
    final String rawId = _firestore.collection('eventQrCodes').doc().id;
    return 'PLUTO-${rawId.toUpperCase()}';
  }

  Stream<List<EventQrCode>> _watchEventQrCodes() {
    return _firestore.collection('eventQrCodes').snapshots().map(
      (QuerySnapshot<Map<String, dynamic>> snapshot) {
        final List<EventQrCode> qrCodes =
            snapshot.docs.map(EventQrCode.fromSnapshot).toList();
        qrCodes.sort((EventQrCode a, EventQrCode b) {
          if (a.isActive != b.isActive) {
            return a.isActive ? -1 : 1;
          }

          final DateTime aDate = a.updatedAt ??
              a.createdAt ??
              DateTime.fromMillisecondsSinceEpoch(0);
          final DateTime bDate = b.updatedAt ??
              b.createdAt ??
              DateTime.fromMillisecondsSinceEpoch(0);
          return bDate.compareTo(aDate);
        });
        return qrCodes;
      },
    );
  }

  Future<void> _saveEventQrCode() async {
    final String eventName = _eventQrNameController.text.trim();
    if (eventName.isEmpty) {
      setState(() {
        _say('Give the QR code an event name.');
      });
      return;
    }

    final int? pointsAwarded =
        int.tryParse(_eventQrPointsController.text.trim());
    if (pointsAwarded == null || pointsAwarded <= 0) {
      setState(() {
        _say('Points must be a whole number above 0.');
      });
      return;
    }

    final String normalizedCode =
        _eventQrCodeController.text.trim().toUpperCase();
    if (normalizedCode.isEmpty) {
      setState(() {
        _say('The QR code needs a code value.');
      });
      return;
    }

    if (_eventQrTicketRequired && _eventQrTicketingEventId.isEmpty) {
      setState(() {
        _say('Choose the ticketed event, or turn off "Ticket holders only" for a walk-in event.');
      });
      return;
    }

    setState(() {
      _isSavingEventQr = true;
    });

    try {
      final QuerySnapshot<Map<String, dynamic>> existingCodeQuery =
          await _firestore
              .collection('eventQrCodes')
              .where('code', isEqualTo: normalizedCode)
              .limit(2)
              .get();
      final bool codeUsedByAnotherDoc = existingCodeQuery.docs.any(
        (QueryDocumentSnapshot<Map<String, dynamic>> doc) =>
            doc.id != _editingEventQrId,
      );
      if (codeUsedByAnotherDoc) {
        if (!mounted) {
          return;
        }
        setState(() {
          _say('Another QR code already uses that value. Generate a new one.');
          _isSavingEventQr = false;
        });
        return;
      }

      final DocumentReference<Map<String, dynamic>> eventQrDoc =
          (_editingEventQrId == null || _editingEventQrId!.isEmpty)
              ? _firestore.collection('eventQrCodes').doc()
              : _firestore.collection('eventQrCodes').doc(_editingEventQrId);
      final DocumentSnapshot<Map<String, dynamic>> existingSnapshot =
          await eventQrDoc.get();

      final Map<String, dynamic> payload = <String, dynamic>{
        'eventName': eventName,
        'code': normalizedCode,
        'pointsAwarded': pointsAwarded,
        'notes': _eventQrNotesController.text.trim(),
        'isActive': _eventQrIsActive,
        // The server only awards points to verified accounts holding a valid
        // ticket for this event, unless an admin turns that off.
        'ticketRequired': _eventQrTicketRequired,
        'ticketingEventId': _eventQrTicketingEventId,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (!existingSnapshot.exists) {
        payload['createdAt'] = FieldValue.serverTimestamp();
        payload['totalClaims'] = 0;
      }

      await eventQrDoc.set(payload, SetOptions(merge: true));
      if (!mounted) {
        return;
      }
      setState(() {
        _editingEventQrId = null;
        _editor = null;
        _eventQrCodeController.text = normalizedCode;
        _say('QR code saved.');
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _say('Could not save the QR code: $error');
      });
    } finally {
      if (mounted) {
        setState(() {
          _isSavingEventQr = false;
        });
      }
    }
  }

  Future<void> _deleteEventQrCode(EventQrCode eventQrCode) async {
    final bool shouldDelete = await confirmAdminDelete(
      context,
      title: 'Delete this QR code?',
      body: 'The code for "${eventQrCode.eventName}" stops working. Points people '
          'already earned stay in their history.',
    );
    if (!shouldDelete) {
      return;
    }

    try {
      await _firestore.collection('eventQrCodes').doc(eventQrCode.id).delete();
      if (!mounted) {
        return;
      }
      setState(() {
        if (_editingEventQrId == eventQrCode.id) {
          _editingEventQrId = null;
          _editor = null;
        }
        _say('QR code deleted.');
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _say('Could not delete the QR code: $error');
      });
    }
  }

  Future<void> _copyEventQrCodeToClipboard(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) {
      return;
    }
    setState(() {
      _say('Code copied.');
    });
  }

  Future<void> _downloadEventQrCode(EventQrCode eventQrCode) async {
    final String normalizedCode = eventQrCode.code.trim();
    if (normalizedCode.isEmpty) {
      setState(() {
        _say('This QR code has no value to download.');
      });
      return;
    }

    try {
      final QrPainter painter = QrPainter(
        data: normalizedCode,
        version: QrVersions.auto,
        gapless: true,
        eyeStyle: const QrEyeStyle(color: Colors.black),
        dataModuleStyle: const QrDataModuleStyle(color: Colors.black),
      );
      final ByteData? qrImageData = await painter.toImageData(1200);
      if (qrImageData == null) {
        if (!mounted) {
          return;
        }
        setState(() {
          _say('The QR image could not be created.');
        });
        return;
      }

      final Uint8List pngBytes = qrImageData.buffer.asUint8List();
      final String fileName =
          '${_sanitizeFileSegment(eventQrCode.eventName)}_qr.png';
      final String? savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Download QR Code',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: <String>['png'],
        bytes: pngBytes,
      );

      if (!mounted) {
        return;
      }
      setState(() {
        if (kIsWeb) {
          _say('QR code download started.');
        } else if (savedPath == null || savedPath.isEmpty) {
          _say('Download cancelled.');
        } else {
          _say('QR code saved to $savedPath');
        }
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _say('Could not download the QR code: $error');
      });
    }
  }

  void _editEventQrCode(EventQrCode eventQrCode) {
    setState(() {
      _editor = _AdminEditor.eventQr;
      _editingEventQrId = eventQrCode.id;
      _eventQrNameController.text = eventQrCode.eventName;
      _eventQrCodeController.text = eventQrCode.code;
      _eventQrPointsController.text = eventQrCode.pointsAwarded.toString();
      _eventQrNotesController.text = eventQrCode.notes;
      _eventQrIsActive = eventQrCode.isActive;
      _eventQrTicketRequired = eventQrCode.ticketRequired;
      _eventQrTicketingEventId = eventQrCode.ticketingEventId;
    });
  }

  void _startNewEventQrCode() {
    setState(() {
      _editor = _AdminEditor.eventQr;
      _editingEventQrId = null;
      _eventQrNameController.clear();
      _eventQrCodeController.text = _generateEventQrCodeValue();
      _eventQrPointsController.text = '50';
      _eventQrNotesController.clear();
      _eventQrIsActive = true;
      _eventQrTicketRequired = true;
      _eventQrTicketingEventId = '';
    });
  }

  /// Sign-in, permission and error states share one quiet card.
  Widget _buildNotice({
    required String title,
    required String body,
    List<String> details = const <String>[],
    Widget? action,
  }) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    body,
                    style: const TextStyle(
                      color: PlutoColors.muted,
                      height: 1.5,
                    ),
                  ),
                  if (details.isNotEmpty) const SizedBox(height: 16),
                  for (final String line in details)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: SelectableText(
                        line,
                        style: const TextStyle(fontSize: 13, height: 1.4),
                      ),
                    ),
                  if (action != null) ...<Widget>[
                    const SizedBox(height: 20),
                    action,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSignedOutState() => _buildNotice(
        title: 'Sign in to open admin',
        body: 'Admin tools are only available to Pluto staff accounts.',
        action: FilledButton(
          onPressed: () => context.go('/sign-on'),
          child: const Text('Sign in'),
        ),
      );

  Widget _buildUnauthorizedState(User user) => _buildNotice(
        title: 'This account isn’t an admin',
        body: 'You’re signed in as ${user.email ?? user.uid}. Ask another admin '
            'to add this account, and send them the details below.',
        details: <String>[
          'Account ID: ${user.uid}',
          'Project: ${Firebase.app().options.projectId}',
          'Access record: adminUsers/${user.uid}',
        ],
      );

  Widget _buildAdminReadErrorState(User user, Object? error) {
    final String errorMessage = error is FirebaseException
        ? '${error.code}: ${error.message ?? 'Unknown Firestore error'}'
        : error?.toString() ?? 'Unknown error';
    return _buildNotice(
      title: 'Admin access could not be checked',
      body: 'Reload the page. If it keeps happening, the database rules may be '
          'blocking the check.',
      details: <String>[
        'Error: $errorMessage',
        'Account ID: ${user.uid}',
        'Project: ${Firebase.app().options.projectId}',
        'Access record: adminUsers/${user.uid}',
      ],
    );
  }

  void _openAdminHome() => context.go('/admin');

  void _openTicketing(String path) => htmlNavigateTo(_eventManagementUrl(path));

  Widget _buildAdminHome(User user) {
    return AdminSplitView(
      header: AdminPageHeader(
        title: 'Admin',
        description: 'Signed in as ${user.email ?? user.uid}',
      ),
      list: AdminListCard(
        children: <Widget>[
          for (final AdminSection section in AdminSection.values)
            AdminRow(
              leading: AdminThumb(icon: section.icon),
              title: section.label,
              details: <String>[section.description],
              onTap: () => context.go(section.routePath),
              trailing: const <Widget>[_RowChevron()],
            ),
        ],
      ),
    );
  }

  Widget _buildEventsSection() {
    return AdminSplitView(
      header: AdminPageHeader(
        title: 'Events',
        description:
            'Build event pages, set up tickets and RSVPs, and follow sales.',
        onBack: _openAdminHome,
        actions: <Widget>[
          FilledButton.icon(
            onPressed: () => _openTicketing('/tickets/admin'),
            icon: const Icon(Icons.event_outlined),
            label: const Text('Open Event Studio'),
          ),
        ],
      ),
      list: AdminListCard(
        title: 'Go straight to',
        children: <Widget>[
          AdminRow(
            leading: const AdminThumb(icon: Icons.receipt_long_outlined),
            title: 'All orders',
            details: const <String>['Find an order, refund it or resend tickets.'],
            onTap: () => _openTicketing('/tickets/admin?view=orders'),
            trailing: const <Widget>[_RowChevron()],
          ),
          AdminRow(
            leading: const AdminThumb(icon: Icons.qr_code_scanner),
            title: 'Door check-in',
            details: const <String>['Scan tickets and check people in.'],
            onTap: () => _openTicketing('/tickets/staff'),
            trailing: const <Widget>[_RowChevron()],
          ),
          AdminRow(
            leading: const AdminThumb(icon: Icons.monitor_heart_outlined),
            title: 'System health',
            details: const <String>[
              'Payments, emails and refunds that need a look.',
            ],
            onTap: () => _openTicketing('/tickets/admin?view=health'),
            trailing: const <Widget>[_RowChevron()],
          ),
        ],
      ),
    );
  }

  String _eventManagementUrl(String path) {
    return ticketingBaseUri().resolve(path).toString();
  }

  Widget _buildAuthorizedAdminContent(User user) {
    switch (widget.section) {
      case null:
        return _buildAdminHome(user);
      case AdminSection.festivals:
        return const FestivalAdminPanel();
      case AdminSection.rentals:
        return const RentalsAdminPanel();
      case AdminSection.events:
        return _buildEventsSection();
      case AdminSection.rewards:
        return _buildRewardsSection();
      case AdminSection.links:
        return _buildLinksSection();
    }
  }

  Widget _buildRewardsSection() {
    final (String, VoidCallback)? add = switch (_rewardsView) {
      _RewardsView.shop => ('Add reward', _startNewRewardItem),
      _RewardsView.qrCodes => ('Add QR code', _startNewEventQrCode),
      _RewardsView.claims => null,
    };
    return AdminSplitView(
      key: ValueKey<_RewardsView>(_rewardsView),
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          AdminPageHeader(
            title: 'Rewards',
            description: switch (_rewardsView) {
              _RewardsView.shop => 'What members can spend Pluto Points on.',
              _RewardsView.qrCodes =>
                'Codes people scan at an event to earn Pluto Points.',
              _RewardsView.claims => 'The latest scans, newest first.',
            },
            onBack: _openAdminHome,
            actions: <Widget>[
              if (add != null)
                FilledButton.icon(
                  onPressed: add.$2,
                  icon: const Icon(Icons.add),
                  label: Text(add.$1),
                ),
            ],
          ),
          const SizedBox(height: 18),
          SegmentedButton<_RewardsView>(
            showSelectedIcon: false,
            segments: const <ButtonSegment<_RewardsView>>[
              ButtonSegment<_RewardsView>(
                value: _RewardsView.shop,
                label: Text('Shop'),
              ),
              ButtonSegment<_RewardsView>(
                value: _RewardsView.qrCodes,
                label: Text('QR codes'),
              ),
              ButtonSegment<_RewardsView>(
                value: _RewardsView.claims,
                label: Text('Claims'),
              ),
            ],
            selected: <_RewardsView>{_rewardsView},
            onSelectionChanged: (Set<_RewardsView> value) => setState(() {
              _rewardsView = value.single;
              _editor = null;
            }),
          ),
        ],
      ),
      list: switch (_rewardsView) {
        _RewardsView.shop => _buildRewardItems(),
        _RewardsView.qrCodes => _buildEventQrCodes(),
        _RewardsView.claims => _buildEventQrClaims(),
      },
      editor: switch (_editor) {
        _AdminEditor.reward => _buildRewardEditor(),
        _AdminEditor.eventQr => _buildEventQrEditor(),
        _ => null,
      },
    );
  }

  Widget _buildLinksSection() {
    return AdminSplitView(
      header: AdminPageHeader(
        title: 'Links',
        description: 'What people see at pluto.events/links, in order.',
        onBack: _openAdminHome,
        actions: <Widget>[
          FilledButton.icon(
            onPressed: _startNewLinkItem,
            icon: const Icon(Icons.add),
            label: const Text('Add link'),
          ),
        ],
      ),
      list: _buildLinksItems(),
      editor: _editor == _AdminEditor.link ? _buildLinksEditor() : null,
    );
  }

  /// Upload and remove buttons with the current picture beside them.
  Widget _buildImagePicker({
    required ImageProvider? image,
    required IconData icon,
    required bool busy,
    required VoidCallback onPick,
    required VoidCallback onRemove,
    bool round = false,
  }) {
    return Row(
      children: <Widget>[
        AdminThumb(icon: icon, image: image, round: round),
        const SizedBox(width: 14),
        Expanded(
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            children: <Widget>[
              ElevatedButton(
                onPressed: busy ? null : onPick,
                child: Text(image == null ? 'Upload image' : 'Replace image'),
              ),
              if (image != null)
                TextButton(
                  onPressed: busy ? null : onRemove,
                  child: const Text('Remove'),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRewardEditor() {
    final Uint8List? imageBytes = decodeDataUrl(_rewardImageDataUrl);
    return AdminEditorCard(
      title: _editingRewardId == null ? 'Add reward' : 'Edit reward',
      onClose: _isSavingReward ? null : _closeEditor,
      saveLabel: _isSavingReward ? 'Saving...' : 'Save reward',
      onSave: _isSavingReward ? null : _saveRewardItem,
      children: <Widget>[
        _field(_rewardNameController, 'Name'),
        _field(_rewardDescriptionController, 'Description', lines: 3),
        _field(_rewardPointsCostController, 'Cost in Pluto Points',
            number: true),
        _field(
          _rewardInventoryController,
          'How many are available',
          helper: 'Leave blank for unlimited.',
          number: true,
        ),
        _field(_rewardCategoryController, 'Category (optional)'),
        _buildImagePicker(
          image: imageBytes == null ? null : MemoryImage(imageBytes),
          icon: Icons.redeem,
          busy: _isSavingReward,
          onPick: _pickRewardImage,
          onRemove: () => setState(() => _rewardImageDataUrl = ''),
        ),
        const SizedBox(height: 8),
        _switch(
          title: 'Show in the reward shop',
          value: _rewardIsActive,
          onChanged: (bool value) => setState(() => _rewardIsActive = value),
        ),
      ],
    );
  }

  Widget _deleteButton(VoidCallback onPressed) => IconButton(
        tooltip: 'Delete',
        onPressed: onPressed,
        icon: const Icon(Icons.delete_outline, color: PlutoColors.muted),
      );

  Widget _buildRewardItems() {
    return StreamBuilder<List<RewardItem>>(
      stream: _rewardItems,
      initialData: _rewardItems.latest,
      builder:
          (BuildContext context, AsyncSnapshot<List<RewardItem>> snapshot) {
        if (snapshot.hasError) {
          return AdminEmptyState(
            icon: Icons.error_outline,
            title: 'Rewards could not be loaded',
            body: '${snapshot.error}',
          );
        }
        final List<RewardItem>? rewards = snapshot.data;
        if (rewards == null) return const AdminLoading();
        if (rewards.isEmpty) {
          return const AdminEmptyState(
            icon: Icons.redeem,
            title: 'No rewards yet',
            body: 'Add something members can trade their points for.',
          );
        }
        return AdminListCard(
          children: <Widget>[
            for (final RewardItem reward in rewards)
              AdminRow(
                leading: AdminThumb(
                  icon: Icons.redeem,
                  image: reward.imageBytes == null
                      ? null
                      : MemoryImage(reward.imageBytes!),
                ),
                title: reward.name.isEmpty ? 'Untitled reward' : reward.name,
                pill: AdminPill.visibility(visible: reward.isActive),
                details: <String>[
                  <String>[
                    '${reward.pointsCost} points',
                    switch (reward.inventory) {
                      null => 'Unlimited stock',
                      0 => 'Out of stock',
                      final int left => '$left in stock',
                    },
                    if (reward.category.isNotEmpty) reward.category,
                  ].join(', '),
                  reward.description,
                ],
                selected: _editor == _AdminEditor.reward &&
                    _editingRewardId == reward.id,
                onTap: () => _editRewardItem(reward),
                trailing: <Widget>[
                  _deleteButton(() => _deleteRewardItem(reward)),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _buildLinksEditor() {
    final Uint8List? imageBytes = decodeDataUrl(_linkImageDataUrl);
    final String externalImage = _linkImageUrlController.text.trim();
    final ImageProvider? image = imageBytes != null
        ? MemoryImage(imageBytes)
        : externalImage.isNotEmpty
            ? NetworkImage(externalImage) as ImageProvider
            : _linkAssetImagePath.isNotEmpty
                ? AssetImage(_linkAssetImagePath)
                : null;
    return AdminEditorCard(
      title: _editingLinkItemId == null ? 'Add link' : 'Edit link',
      onClose: _isSavingLinkItem ? null : _closeEditor,
      saveLabel: _isSavingLinkItem ? 'Saving...' : 'Save link',
      onSave: _isSavingLinkItem ? null : _saveLinkItem,
      children: <Widget>[
        _field(_linkTitleController, 'Title'),
        _field(_linkUrlController, 'Web address',
            helper: 'For example, https://instagram.com/pluto.events.avl',
            keyboardType: TextInputType.url),
        _switch(
          title: 'Show on the links page',
          value: _linkIsActive,
          onChanged: (bool value) => setState(() => _linkIsActive = value),
        ),
        AdminFieldGroup(
          title: 'Picture',
          children: <Widget>[
            _buildImagePicker(
              image: image,
              icon: iconForLinksCodePoint(_linkIconCodePoint),
              round: _linkIsImageCircular,
              busy: _isSavingLinkItem,
              onPick: _pickLinkImage,
              onRemove: () => setState(() {
                _linkImageDataUrl = '';
                _linkImageUrlController.clear();
                _linkImageStoragePath = '';
                _linkImageUploadPending = false;
                _linkAssetImagePath = '';
              }),
            ),
            const SizedBox(height: 14),
            _field(
              _linkImageUrlController,
              'Or use an image from the web (optional)',
              keyboardType: TextInputType.url,
              onChanged: (_) => setState(() {}),
            ),
            _switch(
              title: 'Crop the picture to a circle',
              value: _linkIsImageCircular,
              onChanged: (bool value) =>
                  setState(() => _linkIsImageCircular = value),
            ),
          ],
        ),
        AdminFieldGroup(
          title: 'Placement',
          children: <Widget>[
            _field(
              _linkSectionHeadingController,
              'Section heading (optional)',
              helper: 'Links with the same heading are grouped together. '
                  'Leave blank for the top of the page.',
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: _field(_linkSectionOrderController, 'Section order',
                      number: true),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _field(_linkSortOrderController, 'Link order',
                      number: true),
                ),
              ],
            ),
            const Text(
              'Lower numbers come first.',
              style: TextStyle(color: PlutoColors.muted, fontSize: 13),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildLinksItems() {
    return StreamBuilder<List<LinksPageItem>>(
      stream: _linkItems,
      initialData: _linkItems.latest,
      builder:
          (BuildContext context, AsyncSnapshot<List<LinksPageItem>> snapshot) {
        if (snapshot.hasError) {
          return AdminEmptyState(
            icon: Icons.error_outline,
            title: 'Links could not be loaded',
            body: '${snapshot.error}',
          );
        }
        final List<LinksPageItem>? items = snapshot.data;
        if (items == null) return const AdminLoading();
        if (items.isEmpty) {
          return const AdminEmptyState(
            icon: Icons.link,
            title: 'No links yet',
            body: 'Add the first button for the links page.',
          );
        }
        // Group exactly as the page does: items arrive sorted by section.
        final Map<String, List<LinksPageItem>> sections =
            <String, List<LinksPageItem>>{};
        for (final LinksPageItem item in items) {
          sections
              .putIfAbsent(item.sectionHeading, () => <LinksPageItem>[])
              .add(item);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final MapEntry<String, List<LinksPageItem>> section
                in sections.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 24),
                child: AdminListCard(
                  title: section.key.isEmpty ? 'Top of the page' : section.key,
                  children: <Widget>[
                    for (final LinksPageItem item in section.value)
                      AdminRow(
                        leading: AdminThumb(
                          icon: item.iconData,
                          image: item.imageProvider,
                          round: item.isImageCircular,
                        ),
                        title: item.title.isEmpty ? 'Untitled link' : item.title,
                        pill: item.isActive
                            ? null
                            : const AdminPill.visibility(visible: false),
                        details: <String>[item.url],
                        selected: _editor == _AdminEditor.link &&
                            _editingLinkItemId == item.id,
                        onTap: () => _editLinkItem(item),
                        trailing: <Widget>[
                          _deleteButton(() => _deleteLinkItem(item)),
                        ],
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Future<List<_TicketedEventOption>> _loadTicketedEvents() async {
    final QuerySnapshot<Map<String, dynamic>> snapshot =
        await _firestore.collection('publishedEvents').get();
    final List<_TicketedEventOption> events = snapshot.docs
        .map((QueryDocumentSnapshot<Map<String, dynamic>> doc) =>
            _TicketedEventOption(
              id: doc.id,
              title: (doc.data()['title'] as String? ?? '').trim(),
              startAt: DateTime.tryParse(
                  doc.data()['startAt'] as String? ?? ''),
            ))
        .toList();
    events.sort((_TicketedEventOption a, _TicketedEventOption b) =>
        (b.startAt ?? DateTime(0)).compareTo(a.startAt ?? DateTime(0)));
    return events;
  }

  Widget _buildTicketedEventPicker() {
    return FutureBuilder<List<_TicketedEventOption>>(
      future: _ticketedEvents ??= _loadTicketedEvents(),
      builder: (BuildContext context,
          AsyncSnapshot<List<_TicketedEventOption>> snapshot) {
        final List<_TicketedEventOption> options =
            List<_TicketedEventOption>.of(
                snapshot.data ?? const <_TicketedEventOption>[]);
        final String selected = _eventQrTicketingEventId;
        if (selected.isNotEmpty &&
            !options.any((_TicketedEventOption o) => o.id == selected)) {
          options.insert(0,
              _TicketedEventOption(id: selected, title: 'Event $selected'));
        }
        if (snapshot.hasError) {
          return const Text(
            'Ticketed events could not be loaded. Reload the page to link this QR code.',
            style: TextStyle(color: PlutoColors.danger),
          );
        }
        return DropdownButtonFormField<String>(
          key: ValueKey<String>('qr-event-${_editingEventQrId ?? 'new'}-$selected-${options.length}'),
          initialValue: selected.isEmpty ? null : selected,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Ticketed event'),
          hint: Text(
            snapshot.connectionState == ConnectionState.done
                ? 'Choose the event attendees need a ticket for'
                : 'Loading events...',
            overflow: TextOverflow.ellipsis,
          ),
          items: options
              .map((_TicketedEventOption option) => DropdownMenuItem<String>(
                    value: option.id,
                    child: Text(option.label, overflow: TextOverflow.ellipsis),
                  ))
              .toList(),
          onChanged: _isSavingEventQr
              ? null
              : (String? value) {
                  setState(() {
                    _eventQrTicketingEventId = value ?? '';
                  });
                },
        );
      },
    );
  }

  Widget _buildEventQrEditor() {
    final String previewCode = _eventQrCodeController.text.trim().toUpperCase();
    return AdminEditorCard(
      title: _editingEventQrId == null ? 'Add QR code' : 'Edit QR code',
      description: 'People scan it at the event to earn Pluto Points.',
      onClose: _isSavingEventQr ? null : _closeEditor,
      saveLabel: _isSavingEventQr ? 'Saving...' : 'Save QR code',
      onSave: _isSavingEventQr ? null : _saveEventQrCode,
      children: <Widget>[
        _field(_eventQrNameController, 'Event name'),
        _field(_eventQrPointsController, 'Points awarded', number: true),
        _switch(
          title: 'Ticket holders only',
          subtitle: 'Only verified accounts with a valid ticket can claim. '
              'Turn off for walk-in events without tickets.',
          value: _eventQrTicketRequired,
          onChanged: (bool value) =>
              setState(() => _eventQrTicketRequired = value),
        ),
        if (_eventQrTicketRequired) ...<Widget>[
          const SizedBox(height: 10),
          _buildTicketedEventPicker(),
          const SizedBox(height: 6),
        ],
        _switch(
          title: 'Accept scans',
          value: _eventQrIsActive,
          onChanged: (bool value) => setState(() => _eventQrIsActive = value),
        ),
        const SizedBox(height: 8),
        _field(
          _eventQrNotesController,
          'Notes (optional)',
          helper: 'Only admins see these.',
          lines: 2,
        ),
        AdminFieldGroup(
          title: 'The code',
          children: <Widget>[
            _field(
              _eventQrCodeController,
              'Code value',
              onChanged: (_) => setState(() {}),
            ),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: <Widget>[
                ElevatedButton(
                  onPressed: _isSavingEventQr
                      ? null
                      : () => setState(() {
                            _eventQrCodeController.text =
                                _generateEventQrCodeValue();
                          }),
                  child: const Text('Generate new'),
                ),
                OutlinedButton(
                  onPressed: previewCode.isEmpty || _isSavingEventQr
                      ? null
                      : () => _copyEventQrCodeToClipboard(previewCode),
                  child: const Text('Copy'),
                ),
              ],
            ),
            if (previewCode.isNotEmpty) ...<Widget>[
              const SizedBox(height: 18),
              Center(child: _qrTile(previewCode, 180)),
            ],
          ],
        ),
      ],
    );
  }

  /// QR codes always sit on white with a quiet zone so cameras can read them.
  Widget _qrTile(String code, double size) => Container(
        padding: EdgeInsets.all(size < 80 ? 4 : 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(size < 80 ? 8 : 14),
        ),
        child: QrImageView(
          data: code,
          size: size,
          padding: EdgeInsets.zero,
          backgroundColor: Colors.white,
        ),
      );

  Widget _buildEventQrCodes() {
    return StreamBuilder<List<EventQrCode>>(
      stream: _eventQrCodes,
      initialData: _eventQrCodes.latest,
      builder:
          (BuildContext context, AsyncSnapshot<List<EventQrCode>> snapshot) {
        if (snapshot.hasError) {
          return AdminEmptyState(
            icon: Icons.error_outline,
            title: 'QR codes could not be loaded',
            body: '${snapshot.error}',
          );
        }
        final List<EventQrCode>? qrCodes = snapshot.data;
        if (qrCodes == null) return const AdminLoading();
        if (qrCodes.isEmpty) {
          return const AdminEmptyState(
            icon: Icons.qr_code_2,
            title: 'No QR codes yet',
            body: 'Add one for your next event and print it for the door.',
          );
        }
        return AdminListCard(
          children: <Widget>[
            for (final EventQrCode qr in qrCodes)
              AdminRow(
                leading: qr.code.isEmpty
                    ? const AdminThumb(icon: Icons.qr_code_2)
                    : ExcludeSemantics(child: _qrTile(qr.code, 40)),
                title: qr.eventName.isEmpty ? 'Untitled event' : qr.eventName,
                pill: AdminPill(
                  qr.isActive ? 'Accepting scans' : 'Off',
                  tone: qr.isActive ? AdminTone.good : AdminTone.quiet,
                ),
                details: <String>[
                  <String>[
                    '${qr.pointsAwarded} points',
                    'claimed ${qr.totalClaims} ${qr.totalClaims == 1 ? 'time' : 'times'}',
                    if (!qr.ticketRequired) 'no ticket needed',
                  ].join(', '),
                  qr.notes,
                ],
                selected: _editor == _AdminEditor.eventQr &&
                    _editingEventQrId == qr.id,
                onTap: () => _editEventQrCode(qr),
                trailing: <Widget>[
                  IconButton(
                    tooltip: 'Download QR image',
                    onPressed: () => _downloadEventQrCode(qr),
                    icon: const Icon(Icons.download_outlined,
                        color: PlutoColors.muted),
                  ),
                  PopupMenuButton<VoidCallback>(
                    tooltip: 'More actions',
                    iconColor: PlutoColors.muted,
                    onSelected: (VoidCallback action) => action(),
                    itemBuilder: (BuildContext context) =>
                        <PopupMenuEntry<VoidCallback>>[
                      PopupMenuItem<VoidCallback>(
                        value: () => _copyEventQrCodeToClipboard(qr.code),
                        child: const Text('Copy code'),
                      ),
                      PopupMenuItem<VoidCallback>(
                        value: () => _deleteEventQrCode(qr),
                        child: const Text('Delete'),
                      ),
                    ],
                  ),
                ],
              ),
          ],
        );
      },
    );
  }

  String _claimIdentityLabel(EventQrClaimRecord claim) {
    final String displayName = claim.claimedByDisplayName.trim();
    final String email = claim.claimedByEmail.trim();

    if (displayName.isNotEmpty && email.isNotEmpty) {
      return '$displayName ($email)';
    }
    if (email.isNotEmpty) {
      return email;
    }
    if (displayName.isNotEmpty) {
      return '$displayName (${claim.uid})';
    }
    return claim.uid;
  }

  Widget _buildEventQrClaims() {
    return StreamBuilder<List<EventQrClaimRecord>>(
      stream: _eventQrClaims,
      initialData: _eventQrClaims.latest,
      builder: (BuildContext context,
          AsyncSnapshot<List<EventQrClaimRecord>> snapshot) {
        if (snapshot.hasError) {
          return AdminEmptyState(
            icon: Icons.error_outline,
            title: 'Claims could not be loaded',
            body: '${snapshot.error}',
          );
        }
        final List<EventQrClaimRecord>? claims = snapshot.data;
        if (claims == null) return const AdminLoading();
        if (claims.isEmpty) {
          return const AdminEmptyState(
            icon: Icons.history,
            title: 'No claims yet',
            body: 'Scans show up here as people earn points at events.',
          );
        }
        return AdminListCard(
          children: <Widget>[
            for (final EventQrClaimRecord claim in claims)
              AdminRow(
                title: _claimIdentityLabel(claim),
                details: <String>[
                  if (claim.eventName.isEmpty)
                    'Untitled event'
                  else
                    claim.eventName,
                  <String>[
                    _formatDate(claim.createdAt),
                    if (claim.code.isEmpty) claim.eventQrCodeId else claim.code,
                  ].where((String part) => part.isNotEmpty).join(', '),
                ],
                trailing: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      '+${claim.pointsAwarded}',
                      semanticsLabel: '${claim.pointsAwarded} points',
                      style: const TextStyle(
                        color: PlutoColors.mint,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }

  String _formatDate(DateTime? date) {
    if (date == null) {
      return '';
    }
    return DateFormat('MMM d, y, h:mm a').format(date.toLocal());
  }

  String _sanitizeFileSegment(String value) {
    final String normalized = value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (normalized.isEmpty) {
      return 'event';
    }
    return normalized;
  }

  String _mimeTypeForExtension(String extension) {
    switch (extension.toLowerCase()) {
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'webp':
        return 'image/webp';
      default:
        return 'application/octet-stream';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: adminTheme(),
      child: Scaffold(
        appBar: const NavBar(isDarkModeBtnVisible: true),
        body: Stack(
          children: <Widget>[
            const PlutoBackground(),
            StreamBuilder<User?>(
              stream: FirebaseAuth.instance.authStateChanges(),
              builder:
                  (BuildContext context, AsyncSnapshot<User?> authSnapshot) {
                if (authSnapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                final User? user = authSnapshot.data;
                if (user == null) {
                  return _buildSignedOutState();
                }

                return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                  stream: FirebaseFirestore.instance
                      .collection('adminUsers')
                      .doc(user.uid)
                      .snapshots(),
                  builder: (BuildContext context,
                      AsyncSnapshot<DocumentSnapshot<Map<String, dynamic>>>
                          adminSnapshot) {
                    if (adminSnapshot.connectionState ==
                        ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator());
                    }

                    if (adminSnapshot.hasError) {
                      return _buildAdminReadErrorState(
                        user,
                        adminSnapshot.error,
                      );
                    }

                    final bool isAdmin = adminSnapshot.data?.exists ?? false;
                    if (!isAdmin) {
                      return _buildUnauthorizedState(user);
                    }

                    return _buildAuthorizedAdminContent(user);
                  },
                );
              },
            ),
            if (_isSavingReward || _isSavingEventQr || _isSavingLinkItem)
              Container(
                color: Colors.black45,
                child: const Center(child: CircularProgressIndicator()),
              ),
          ],
        ),
      ),
    );
  }
}

class _RowChevron extends StatelessWidget {
  const _RowChevron();

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.only(right: 8),
        child: Icon(Icons.chevron_right, color: PlutoColors.muted),
      );
}

class _TicketedEventOption {
  const _TicketedEventOption({
    required this.id,
    required this.title,
    this.startAt,
  });

  final String id;
  final String title;
  final DateTime? startAt;

  String get label {
    final String name = title.isEmpty ? id : title;
    return startAt == null
        ? name
        : '$name · ${DateFormat.yMMMd().format(startAt!.toLocal())}';
  }
}
