import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'src/profile_photo_cropper.dart';
import 'src/theme/pluto_ui.dart';
import 'ticketing_repository.dart';
import 'user_profile_repository.dart';

class EditProfilePage extends StatefulWidget {
  const EditProfilePage({super.key});
  @override
  State<EditProfilePage> createState() => _EditProfilePageState();
}

class _EditProfilePageState extends State<EditProfilePage> {
  final _repository = UserProfileRepository();
  late final Future<UserProfile?> _profile;
  @override
  void initState() {
    super.initState();
    _profile = _loadProfile();
  }

  Future<UserProfile?> _loadProfile() async {
    final user = await FirebaseAuth.instance.authStateChanges().first;
    if (user == null) return null;
    await _repository.ensureProfileForUser(user);
    return _repository
        .watchProfile(
            uid: user.uid,
            fallbackDisplayName: user.displayName ?? 'Pluto Member')
        .first;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<UserProfile?>(
      future: _profile,
      builder: (context, snapshot) {
        final user = FirebaseAuth.instance.currentUser;
        if (user == null)
          return Center(
              child: TextButton(
                  onPressed: () => context.go('/sign-on'),
                  child: const Text('Sign in to edit your profile')));
        if (snapshot.hasError)
          return const Center(
              child: Text(
                  'Could not load your profile. Please return and try again.'));
        if (!snapshot.hasData)
          return const Center(child: CircularProgressIndicator());
        return ColoredBox(
            color: PlutoColors.background,
            child: ProfileEditForm(
                profile: snapshot.data!,
                onBack: () {
                  if (context.canPop())
                    context.pop();
                  else
                    context.go('/profile');
                },
                onSave: (values) async {
                  await _repository.updateProfile(
                      uid: user.uid,
                      displayName: values['displayName']!,
                      homeCity: values['homeCity']!,
                      favoriteGenre: values['favoriteGenre']!,
                      bio: values['bio']!,
                      profileImageDataUrl: values['profileImageDataUrl']!);
                  if (context.mounted) {
                    if (context.canPop())
                      context.pop();
                    else
                      context.go('/profile');
                  }
                }));
      });
}

class ProfileEditForm extends StatefulWidget {
  const ProfileEditForm(
      {super.key,
      required this.profile,
      required this.onSave,
      required this.onBack,
      this.processPhoto});
  final UserProfile profile;

  /// Crops and compresses a photo on the server; returns a data URL.
  /// Defaults to the Pluto API. Tests pass a fake.
  final Future<String> Function(Uint8List bytes, PhotoCrop crop)? processPhoto;
  final Future<void> Function(Map<String, String>) onSave;
  final VoidCallback onBack;
  @override
  State<ProfileEditForm> createState() => _ProfileEditFormState();
}

class _ProfileEditFormState extends State<ProfileEditForm> {
  final _form = GlobalKey<FormState>();
  late final Map<String, TextEditingController> _fields;
  late String _image;
  bool _saving = false;
  bool _processing = false;
  String _error = '';
  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    _fields = {
      for (final entry in {
        'displayName': p.displayName,
        'homeCity': p.homeCity,
        'favoriteGenre': p.favoriteGenre,
        'bio': p.bio
      }.entries)
        entry.key: TextEditingController(text: entry.value)
    };
    _image = p.profileImageDataUrl;
  }

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  static const int _maxPhotoBytes = 15 * 1024 * 1024;

  Future<String> _serverPhoto(Uint8List bytes, PhotoCrop crop) async {
    final Map<String, dynamic> result = await TicketingRepository()
        .request('account/photo', <String, dynamic>{
      'image': base64Encode(bytes),
      'crop': crop.toJson(),
    });
    return result['dataUrl'] as String;
  }

  Future<void> _pickImage() async {
    final result = await FilePicker.platform
        .pickFiles(type: FileType.image, withData: true);
    if (result == null || result.files.isEmpty || !mounted) return;
    final Uint8List? bytes = result.files.first.bytes;
    if (bytes == null || bytes.isEmpty) {
      setState(() => _error = 'That photo could not be opened.');
      return;
    }
    if (bytes.length > _maxPhotoBytes) {
      setState(() => _error = 'Choose a photo smaller than 15 MB.');
      return;
    }
    PhotoCrop? crop;
    try {
      crop = await showProfilePhotoCropper(context, bytes);
    } catch (_) {
      if (mounted) {
        setState(() =>
            _error = 'That photo could not be opened. Try a JPEG or PNG.');
      }
      return;
    }
    if (crop == null || !mounted) return;
    setState(() {
      _processing = true;
      _error = '';
    });
    try {
      final String dataUrl =
          await (widget.processPhoto ?? _serverPhoto)(bytes, crop);
      if (mounted) setState(() => _image = dataUrl);
    } catch (error) {
      if (mounted) {
        setState(() => _error = error is TicketingException
            ? error.message
            : 'Your photo could not be uploaded. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  Future<void> _save() async {
    if (_saving || _processing || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = '';
    });
    try {
      await widget.onSave({
        for (final field in _fields.entries) field.key: field.value.text.trim(),
        'profileImageDataUrl': _image
      });
    } catch (_) {
      if (mounted)
        setState(() =>
            _error = 'Your changes could not be saved. Please try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Uint8List? bytes = decodeDataUrl(_image);
    return ListView(
        padding: EdgeInsets.fromLTRB(
            20, 20, 20, plutoScrollBottomInset(context, 20)),
        children: [
      Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Card(
                color: PlutoColors.surface,
                semanticContainer: false,
                child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Form(
                        key: _form,
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton.icon(
                                      onPressed: _saving ? null : widget.onBack,
                                      icon: const Icon(Icons.arrow_back),
                                      label: const Text('My Profile'))),
                              const Text('Edit profile',
                                  style: TextStyle(
                                      fontSize: 28,
                                      fontWeight: FontWeight.bold)),
                              const SizedBox(height: 20),
                              Center(
                                  child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 250),
                                child: CircleAvatar(
                                    key: ValueKey<int>(
                                        Object.hash(_image, _processing)),
                                    radius: 48,
                                    backgroundImage: bytes == null
                                        ? null
                                        : MemoryImage(bytes),
                                    child: _processing
                                        ? const CircularProgressIndicator()
                                        : bytes == null
                                            ? const Icon(Icons.person,
                                                size: 40)
                                            : null),
                              )),
                              const SizedBox(height: 12),
                              Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: 12,
                                  children: [
                                    TextButton.icon(
                                        onPressed: _saving || _processing
                                            ? null
                                            : _pickImage,
                                        icon: const Icon(
                                            Icons.add_a_photo_outlined),
                                        label: Text(_processing
                                            ? 'Preparing photo…'
                                            : 'Change picture')),
                                    if (_image.isNotEmpty)
                                      TextButton(
                                          onPressed: _saving
                                              ? null
                                              : () =>
                                                  setState(() => _image = ''),
                                          child: const Text('Remove picture')),
                                  ]),
                              for (final field in {
                                'displayName': 'Display Name',
                                'homeCity': 'Home City',
                                'favoriteGenre': 'Favorite Genre',
                                'bio': 'Bio'
                              }.entries)
                                Padding(
                                    padding: const EdgeInsets.only(top: 16),
                                    child: TextFormField(
                                        controller: _fields[field.key],
                                        enabled: !_saving,
                                        maxLines: field.key == 'bio' ? 4 : 1,
                                        maxLength:
                                            field.key == 'bio' ? 1000 : 150,
                                        textCapitalization: field.key == 'bio'
                                            ? TextCapitalization.sentences
                                            : TextCapitalization.words,
                                        decoration: InputDecoration(
                                            labelText: field.value),
                                        validator: field.key == 'displayName'
                                            ? (v) => v!.trim().isEmpty
                                                ? 'Enter your display name.'
                                                : null
                                            : null)),
                              if (_error.isNotEmpty)
                                Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 12),
                                    child: Text(_error,
                                        style: const TextStyle(
                                            color: Colors.orangeAccent))),
                              const SizedBox(height: 20),
                              FilledButton.icon(
                                  onPressed: _saving ? null : _save,
                                  icon: const Icon(Icons.check),
                                  label: Text(
                                      _saving ? 'Saving…' : 'Save profile')),
                            ]))),
              )))
    ]);
  }
}
