import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_preferences.dart';
import 'app_toast.dart';
import 'app_text.dart';
import 'about_page.dart';
import 'chat_backend.dart';
import 'legal_page.dart' show LegalPageScreen, UriLauncher, launchContactEmail;
import 'media_picker.dart' show exportChatBackupJson, importChatBackupJson;

Future<bool> _defaultUriLauncher(Uri _) async => false;

enum _SettingsCategory {
  general('General', 'App-wide preferences', LucideIcons.slidersHorizontal),
  configure(
    'Configure',
    'Personalize your chat experience',
    LucideIcons.slidersHorizontal,
  ),
  personal('Personal', 'Profile and app options', LucideIcons.userRound),
  data('Data', 'Manage locally stored messages', LucideIcons.database);

  const _SettingsCategory(this.title, this.subtitle, this.icon);

  final String title;
  final String subtitle;
  final IconData icon;
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    this.uriLauncher = _defaultUriLauncher,
    this.appPreferences,
    this.apiKeyStore,
    this.onClearMessages,
    this.onReadMessages,
    this.onImportMessages,
    this.openConfigureOnStart = false,
  });

  final UriLauncher uriLauncher;
  final AppPreferences? appPreferences;
  final GeminiApiKeyStore? apiKeyStore;
  final Future<void> Function()? onClearMessages;
  final Future<List<ChatMessageRecord>> Function()? onReadMessages;
  final Future<void> Function(List<ChatMessageRecord>)? onImportMessages;
  final bool openConfigureOnStart;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final AppPreferences _appPreferences;
  late final TextEditingController _displayNameController;
  late final TextEditingController _promptController;
  late final TextEditingController _apiKeyController;
  late final GeminiApiKeyStore _apiKeyStore;
  _SettingsCategory? _category;
  String _selectedCommunicationStyle = '';
  List<String> _apiKeys = [];
  final Set<int> _revealedApiKeys = {};
  int? _editingApiKeyIndex;
  bool _apiKeyLoaded = false;
  bool _apiKeyVisible = false;
  bool _isSavingApiKey = false;
  bool _isLoadingMessages = false;
  List<ChatMessageRecord> _storedMessages = const [];

  @override
  void initState() {
    super.initState();
    if (widget.openConfigureOnStart) {
      _category = _SettingsCategory.configure;
    }
    _appPreferences = widget.appPreferences ?? AppPreferences();
    _apiKeyStore = widget.apiKeyStore ?? SecureGeminiApiKeyStore();
    _displayNameController = TextEditingController(
      text: _appPreferences.displayName,
    );
    _selectedCommunicationStyle = _appPreferences.communicationStyle;
    _promptController = TextEditingController(
      text: _combinedPrompt(
        _appPreferences.responsePreferences,
        _appPreferences.personalContext,
      ),
    );
    _apiKeyController = TextEditingController();
    unawaited(_loadPreferences());
  }

  Future<void> _loadPreferences() async {
    try {
      await _appPreferences.load();
      if (mounted) {
        _displayNameController.text = _appPreferences.displayName;
        setState(() {
          _selectedCommunicationStyle = _appPreferences.communicationStyle;
          _promptController.text = _combinedPrompt(
            _appPreferences.responsePreferences,
            _appPreferences.personalContext,
          );
        });
      }
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  @override
  void dispose() {
    _displayNameController.dispose();
    _promptController.dispose();
    _apiKeyController.dispose();
    if (widget.appPreferences == null) _appPreferences.dispose();
    super.dispose();
  }

  void _showError(Object error) {
    showAppToast(
      context,
      '${appText(context, 'Could not update settings', 'Pengaturan gagal diperbarui')}: $error',
    );
  }

  String _text(String english, String indonesian) =>
      appText(context, english, indonesian);

  String _combinedPrompt(String responsePreferences, String personalContext) {
    final sections = [
      responsePreferences.trim(),
      personalContext.trim(),
    ].where((value) => value.isNotEmpty);
    return sections.join('\n\n');
  }

  Future<void> _chooseTheme() async {
    final selected = await showCupertinoModalPopup<ThemeMode>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(_text('Appearance', 'Tampilan')),
        actions: [
          for (final mode in ThemeMode.values)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(context, mode),
              child: Text(_themeLabel(mode)),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: Text(_text('Cancel', 'Batal')),
        ),
      ),
    );
    if (selected == null) return;
    try {
      await _appPreferences.setThemeMode(selected);
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _chooseLanguage() async {
    final selected = await showCupertinoModalPopup<AppLanguage>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(_text('Language', 'Bahasa')),
        actions: [
          for (final language in AppLanguage.values)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(context, language),
              child: Text(language.label),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: Text(_text('Cancel', 'Batal')),
        ),
      ),
    );
    if (selected == null) return;
    try {
      await _appPreferences.setLanguage(selected);
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  String _themeLabel(ThemeMode mode) => switch (mode) {
    ThemeMode.system => _text('System', 'Sistem'),
    ThemeMode.light => _text('Light', 'Terang'),
    ThemeMode.dark => _text('Dark', 'Gelap'),
  };

  String _categoryTitle(_SettingsCategory category) => switch (category) {
    _SettingsCategory.general => _text('General', 'Umum'),
    _SettingsCategory.configure => _text('Configure', 'Konfigurasi'),
    _SettingsCategory.personal => _text('Personal', 'Pribadi'),
    _SettingsCategory.data => _text('Data', 'Data'),
  };

  String _categorySubtitle(_SettingsCategory category) => switch (category) {
    _SettingsCategory.general => _text(
      'App-wide preferences',
      'Preferensi aplikasi',
    ),
    _SettingsCategory.configure => _text(
      'Personalize your chat experience',
      'Sesuaikan pengalaman chat',
    ),
    _SettingsCategory.personal => _text(
      'Profile and app options',
      'Profil dan opsi aplikasi',
    ),
    _SettingsCategory.data => _text(
      'Manage locally stored messages',
      'Kelola pesan yang tersimpan di perangkat',
    ),
  };

  void _openCategory(_SettingsCategory category) {
    setState(() => _category = category);
    if (category == _SettingsCategory.configure && !_apiKeyLoaded) {
      unawaited(_loadApiKey());
    }
    if (category == _SettingsCategory.data) {
      unawaited(_loadStoredMessages());
    }
  }

  Future<void> _loadStoredMessages() async {
    final readMessages = widget.onReadMessages;
    if (readMessages == null) return;
    setState(() => _isLoadingMessages = true);
    try {
      final messages = await readMessages();
      if (mounted) {
        setState(() {
          _storedMessages = messages;
          _isLoadingMessages = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _isLoadingMessages = false);
        _showError(error);
      }
    }
  }

  Future<void> _exportMessages() async {
    final readMessages = widget.onReadMessages;
    if (readMessages == null) {
      _showError(StateError('Message database is unavailable.'));
      return;
    }
    try {
      final messages = await readMessages();
      final saved = await exportChatBackupJson(
        encodeChatMessageExport(messages),
      );
      if (!mounted || !saved) return;
      setState(() => _storedMessages = messages);
      showAppToast(
        context,
        _text('Chat backup exported', 'Cadangan chat diekspor'),
      );
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _importMessages() async {
    try {
      final json = await importChatBackupJson();
      if (!mounted || json == null) return;
      final messages = decodeChatMessageExport(json);
      final importMessages = widget.onImportMessages;
      if (importMessages == null) {
        _showError(StateError('Message database is unavailable.'));
        return;
      }
      final confirmed = await showCupertinoDialog<bool>(
        context: context,
        builder: (context) => CupertinoAlertDialog(
          title: Text(_text('Restore chat backup?', 'Pulihkan cadangan chat?')),
          content: Text(
            _text(
              'This replaces the current local history with ${messages.length} messages.',
              'Ini mengganti seluruh riwayat lokal dengan ${messages.length} pesan.',
            ),
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_text('Cancel', 'Batal')),
            ),
            CupertinoDialogAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(context, true),
              child: Text(_text('Restore', 'Pulihkan')),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      await importMessages(messages);
      if (!mounted) return;
      setState(() => _storedMessages = messages);
      showAppToast(
        context,
        _text('Chat backup restored', 'Cadangan chat dipulihkan'),
      );
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _loadApiKey() async {
    try {
      final apiKeys = await _readApiKeys();
      if (!mounted) return;
      setState(() {
        _apiKeys = apiKeys;
        _apiKeyLoaded = true;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _apiKeyLoaded = true);
      _showError(error);
    }
  }

  Future<void> _saveApiKey() async {
    final apiKey = _apiKeyController.text.trim();
    if (apiKey.isEmpty) {
      _showError(
        _text('Enter a Gemini API key first.', 'Masukkan API key Gemini.'),
      );
      return;
    }
    if (_apiKeys.asMap().entries.any(
      (entry) => entry.key != _editingApiKeyIndex && entry.value == apiKey,
    )) {
      _showError(
        _text(
          'This API key is already added.',
          'API key ini sudah ditambahkan.',
        ),
      );
      return;
    }
    setState(() => _isSavingApiKey = true);
    try {
      final apiKeys = [..._apiKeys];
      final editingIndex = _editingApiKeyIndex;
      if (editingIndex == null) {
        apiKeys.add(apiKey);
      } else {
        apiKeys[editingIndex] = apiKey;
      }
      await _writeApiKeys(apiKeys);
      if (!mounted) return;
      setState(() {
        _apiKeys = apiKeys;
        _editingApiKeyIndex = null;
        _revealedApiKeys.clear();
        _apiKeyController.clear();
      });
      showAppToast(
        context,
        editingIndex == null
            ? _text(
                'Gemini API key added securely',
                'API key Gemini ditambahkan dengan aman',
              )
            : _text('Gemini API key updated', 'API key Gemini diperbarui'),
      );
    } catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) setState(() => _isSavingApiKey = false);
    }
  }

  void _editApiKey(int index) {
    setState(() {
      _editingApiKeyIndex = index;
      _apiKeyVisible = true;
      _apiKeyController.text = _apiKeys[index];
    });
  }

  void _cancelApiKeyEdit() {
    setState(() {
      _editingApiKeyIndex = null;
      _apiKeyController.clear();
      _apiKeyVisible = false;
    });
  }

  Future<void> _copySavedApiKey(int index) async {
    try {
      await Clipboard.setData(ClipboardData(text: _apiKeys[index]));
      if (mounted) {
        showAppToast(context, _text('API key copied', 'API key disalin'));
      }
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<List<String>> _readApiKeys() async {
    final store = _apiKeyStore;
    if (store is GeminiApiKeyListStore) return store.readAll();
    final apiKey = (await store.read())?.trim();
    return apiKey == null || apiKey.isEmpty ? const [] : [apiKey];
  }

  Future<void> _writeApiKeys(List<String> apiKeys) async {
    final store = _apiKeyStore;
    if (store is GeminiApiKeyListStore) {
      await store.writeAll(apiKeys);
    } else if (apiKeys.isEmpty) {
      await store.delete();
    } else if (apiKeys.length == 1) {
      await store.write(apiKeys.single);
    } else {
      throw StateError(
        'The configured API key store does not support key lists.',
      );
    }
  }

  Future<void> _deleteApiKey(int index) async {
    if (index < 0 || index >= _apiKeys.length) return;
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: Text(
          _text('Delete API key ${index + 1}?', 'Hapus API key ${index + 1}?'),
        ),
        content: Text(
          _text(
            'Other saved keys will remain available for automatic fallback.',
            'API key lain yang tersimpan tetap tersedia untuk digunakan otomatis.',
          ),
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_text('Cancel', 'Batal')),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(_text('Delete', 'Hapus')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final apiKeys = [..._apiKeys]..removeAt(index);
      await _writeApiKeys(apiKeys);
      if (!mounted) return;
      setState(() {
        _apiKeys = apiKeys;
        if (_editingApiKeyIndex == index) {
          _editingApiKeyIndex = null;
          _apiKeyController.clear();
        } else if (_editingApiKeyIndex case final editingIndex?
            when editingIndex > index) {
          _editingApiKeyIndex = editingIndex - 1;
        }
        _revealedApiKeys.clear();
      });
      showAppToast(
        context,
        _text('Gemini API key deleted', 'API key Gemini dihapus'),
      );
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _deleteAllMessages() async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: Text(_text('Delete all messages?', 'Hapus semua pesan?')),
        content: Text(
          _text(
            'This permanently deletes all chat messages stored on this device.',
            'Semua pesan chat yang tersimpan di perangkat ini akan dihapus permanen.',
          ),
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_text('Cancel', 'Batal')),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(_text('Delete all', 'Hapus semua')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final clearMessages = widget.onClearMessages;
    if (clearMessages == null) {
      _showError(StateError('Message database is unavailable.'));
      return;
    }
    try {
      await clearMessages();
      if (!mounted) return;
      if (_category == _SettingsCategory.data) {
        setState(() => _storedMessages = const []);
      }
      showAppToast(
        context,
        _text('All messages deleted', 'Semua pesan dihapus'),
      );
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _saveDisplayName() async {
    try {
      await _appPreferences.setDisplayName(_displayNameController.text);
      if (!mounted) return;
      showAppToast(context, _text('Profile saved', 'Profil tersimpan'));
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _saveAiPromptSettings() async {
    try {
      await _appPreferences.setAiPromptSettings(
        communicationStyle: _selectedCommunicationStyle,
        responsePreferences: _promptController.text,
        personalContext: '',
      );
      if (!mounted) return;
      showAppToast(
        context,
        _text('AI preferences saved', 'Preferensi AI tersimpan'),
      );
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _clearPersonalData() async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: Text(_text('Clear personal profile?', 'Hapus profil pribadi?')),
        content: Text(
          _text(
            'This removes the name and AI preferences saved on this device.',
            'Nama dan preferensi AI yang tersimpan di perangkat ini akan dihapus.',
          ),
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_text('Cancel', 'Batal')),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(_text('Clear', 'Hapus')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _appPreferences.clearPersonalData();
      if (!mounted) return;
      _displayNameController.clear();
      _promptController.clear();
      setState(() => _selectedCommunicationStyle = '');
      showAppToast(
        context,
        _text('Personal profile cleared', 'Profil dihapus'),
      );
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _appPreferences,
      builder: (context, _) {
        final colors = Theme.of(context).colorScheme;
        final category = _category;
        return PopScope(
          canPop: category == null,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _category != null) {
              setState(() => _category = null);
            }
          },
          child: Scaffold(
            backgroundColor: colors.surfaceContainerLowest,
            appBar: CupertinoNavigationBar(
              backgroundColor: colors.surfaceContainerLowest,
              border: null,
              leading: Transform.translate(
                offset: const Offset(-13, 0),
                child: CupertinoButton(
                  padding: EdgeInsets.zero,
                  onPressed: () {
                    if (category != null) {
                      setState(() => _category = null);
                    } else {
                      Navigator.of(context).maybePop();
                    }
                  },
                  child: const Icon(
                    CupertinoIcons.back,
                    color: Color(0xFF007AFF),
                    size: 27,
                  ),
                ),
              ),
              middle: Text(
                category == null
                    ? _text('Settings', 'Pengaturan')
                    : _categoryTitle(category),
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              trailing: category == _SettingsCategory.configure
                  ? CupertinoButton(
                      key: const ValueKey('settings-gemini-help-button'),
                      padding: EdgeInsets.zero,
                      onPressed: _openGeminiHelp,
                      child: const Icon(
                        CupertinoIcons.question_circle,
                        color: Color(0xFF007AFF),
                        size: 23,
                      ),
                    )
                  : null,
            ),
            body: switch (category) {
              null => _settingsHome(),
              _SettingsCategory.general => _generalSettings(),
              _SettingsCategory.configure => _configureSettings(),
              _SettingsCategory.personal => _personalSettings(),
              _SettingsCategory.data => _dataSettings(),
            },
          ),
        );
      },
    );
  }

  Widget _settingsHome() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _IOSSectionLabel(_text('PREFERENCES', 'PREFERENSI')),
          const SizedBox(height: 12),
          for (final category in _SettingsCategory.values) ...[
            _SettingsCategoryTile(
              category: category,
              title: _categoryTitle(category),
              subtitle: _categorySubtitle(category),
              onTap: () => _openCategory(category),
            ),
            const SizedBox(height: 12),
          ],
          const SizedBox(height: 12),
          _IOSSectionLabel(_text('ABOUT & PRIVACY', 'TENTANG & PRIVASI')),
          const SizedBox(height: 12),
          _LegalSettingsTile(
            key: const ValueKey('settings-about'),
            label: _text('About', 'Tentang'),
            icon: CupertinoIcons.info,
            onTap: _openAbout,
          ),
          const SizedBox(height: 10),
          _LegalSettingsTile(
            key: const ValueKey('settings-privacy-policy'),
            label: _text('Privacy Policy', 'Kebijakan Privasi'),
            icon: LucideIcons.shieldCheck,
            onTap: _openPrivacyPolicy,
          ),
          const SizedBox(height: 20),
          _IOSSectionLabel(_text('SUPPORT', 'DUKUNGAN')),
          const SizedBox(height: 12),
          _LegalSettingsTile(
            key: const ValueKey('settings-ask-question'),
            label: _text('Ask a question', 'Ajukan pertanyaan'),
            icon: LucideIcons.mail,
            onTap: () =>
                unawaited(launchContactEmail(context, widget.uriLauncher)),
          ),
        ],
      ),
    );
  }

  void _openAbout() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AboutPage(uriLauncher: widget.uriLauncher),
      ),
    );
  }

  void _openGeminiHelp() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _GeminiApiHelpScreen(appPreferences: _appPreferences),
      ),
    );
  }

  void _openPrivacyPolicy() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LegalPageScreen(uriLauncher: widget.uriLauncher),
      ),
    );
  }

  Widget _generalSettings() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        _IOSSectionLabel(_text('APP SETTINGS', 'PENGATURAN APLIKASI')),
        const SizedBox(height: 12),
        _ConfigureSetting(
          key: const ValueKey('settings-language-card'),
          label: _text('Language', 'Bahasa'),
          subtitle: _appPreferences.language.label,
          icon: LucideIcons.languages,
          onTap: _chooseLanguage,
        ),
        const SizedBox(height: 10),
        _ConfigureSetting(
          key: const ValueKey('settings-appearance-card'),
          label: _text('Appearance', 'Tampilan'),
          subtitle: _themeLabel(_appPreferences.themeMode),
          icon: LucideIcons.palette,
          onTap: _chooseTheme,
        ),
        const SizedBox(height: 20),
        _IOSSectionLabel(_text('APP DATA', 'DATA APLIKASI')),
        const SizedBox(height: 12),
        _ConfigureSetting(
          key: const ValueKey('settings-reset-preferences'),
          label: _text(
            'Reset app preferences',
            'Atur ulang preferensi aplikasi',
          ),
          subtitle: _text(
            'Restore system appearance and English',
            'Kembalikan tampilan sistem dan Bahasa Inggris',
          ),
          icon: LucideIcons.rotateCcw,
          onTap: _resetAppPreferences,
        ),
      ],
    );
  }

  Widget _personalSettings() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        _IOSSectionLabel(_text('PERSONAL INFORMATION', 'INFORMASI PRIBADI')),
        const SizedBox(height: 12),
        _IOSSectionLabel(_text('YOUR DETAILS', 'DETAIL KAMU')),
        const SizedBox(height: 12),
        _IOSCard(
          key: const ValueKey('settings-personal-name-card'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _text('Name', 'Nama'),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                TextField(
                  key: const ValueKey('settings-personal-name-input'),
                  controller: _displayNameController,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _saveDisplayName(),
                  decoration: InputDecoration(
                    hintText: _text('Add your name', 'Tambahkan nama'),
                    suffixIcon: IconButton(
                      key: const ValueKey('settings-personal-name-save'),
                      onPressed: _saveDisplayName,
                      icon: const Icon(CupertinoIcons.checkmark),
                      tooltip: _text('Save name', 'Simpan nama'),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  _text('Communication style', 'Gaya komunikasi'),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (index, option) in [
                      ('Warm and encouraging', _text('Warm', 'Hangat')),
                      ('Casual and friendly', _text('Casual', 'Santai')),
                      ('Direct and concise', _text('Direct', 'To the point')),
                      ('Formal and professional', _text('Formal', 'Formal')),
                    ].indexed)
                      ChoiceChip(
                        key: ValueKey('settings-personal-style-option-$index'),
                        label: Text(option.$2),
                        selected: _selectedCommunicationStyle == option.$1,
                        onSelected: (_) => setState(
                          () => _selectedCommunicationStyle = option.$1,
                        ),
                      ),
                    if (_selectedCommunicationStyle.isNotEmpty &&
                        !const {
                          'Warm and encouraging',
                          'Casual and friendly',
                          'Direct and concise',
                          'Formal and professional',
                        }.contains(_selectedCommunicationStyle))
                      ChoiceChip(
                        key: const ValueKey(
                          'settings-personal-style-option-custom',
                        ),
                        label: Text(_selectedCommunicationStyle),
                        selected: true,
                        onSelected: (_) {},
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  _text('AI prompt', 'Prompt AI'),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                TextField(
                  key: const ValueKey('settings-personal-prompt-input'),
                  controller: _promptController,
                  minLines: 4,
                  maxLines: 8,
                  decoration: InputDecoration(
                    hintText: _text(
                      'Add response preferences or personal context',
                      'Tambahkan preferensi jawaban atau konteks pribadi',
                    ),
                    alignLabelWithHint: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    key: const ValueKey('settings-personal-prompts-save'),
                    onPressed: _saveAiPromptSettings,
                    icon: const Icon(CupertinoIcons.checkmark),
                    label: Text(_text('Save preferences', 'Simpan preferensi')),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 22),
        _IOSSectionLabel(_text('PERSONAL DATA', 'DATA PRIBADI')),
        const SizedBox(height: 12),
        _ConfigureSetting(
          key: const ValueKey('settings-personal-data-card'),
          label: _text('Clear personal profile', 'Hapus profil pribadi'),
          subtitle: _text(
            'Remove your name and AI preferences from this device',
            'Hapus nama dan preferensi AI dari perangkat ini',
          ),
          icon: LucideIcons.trash2,
          onTap: _clearPersonalData,
        ),
      ],
    );
  }

  Future<void> _resetAppPreferences() async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: Text(_text('Reset app preferences?', 'Atur ulang preferensi?')),
        content: Text(
          _text(
            'Appearance and language will return to their defaults.',
            'Tampilan dan bahasa akan dikembalikan ke pengaturan awal.',
          ),
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_text('Cancel', 'Batal')),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(_text('Reset', 'Atur ulang')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _appPreferences.resetAppPreferences();
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Widget _configureSettings() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        _IOSSectionLabel(_text('GEMINI API', 'API GEMINI')),
        const SizedBox(height: 12),
        if (_apiKeys.isNotEmpty) ...[
          _IOSSectionLabel(_text('SAVED API KEYS', 'API KEY TERSIMPAN')),
          const SizedBox(height: 12),
          _IOSCard(
            key: const ValueKey('settings-saved-gemini-api-keys'),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Column(
                children: [
                  for (var index = 0; index < _apiKeys.length; index++) ...[
                    if (index > 0)
                      Divider(
                        height: 1,
                        color: Theme.of(context).colorScheme.outlineVariant,
                      ),
                    SizedBox(
                      key: ValueKey('settings-gemini-api-key-$index'),
                      height: 48,
                      child: Row(
                        children: [
                          Icon(
                            LucideIcons.keyRound,
                            size: 17,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              _revealedApiKeys.contains(index)
                                  ? _apiKeys[index]
                                  : List.filled(
                                      math.min(_apiKeys[index].length, 16),
                                      '•',
                                    ).join(),
                              key: ValueKey(
                                'settings-gemini-api-key-value-$index',
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.onSurface,
                                fontFamily: _revealedApiKeys.contains(index)
                                    ? null
                                    : 'monospace',
                                fontSize: 13,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                          IconButton(
                            key: ValueKey(
                              'settings-gemini-api-key-reveal-$index',
                            ),
                            onPressed: () => setState(() {
                              if (!_revealedApiKeys.add(index)) {
                                _revealedApiKeys.remove(index);
                              }
                            }),
                            tooltip: _revealedApiKeys.contains(index)
                                ? _text('Hide API key', 'Sembunyikan API key')
                                : _text('Show API key', 'Tampilkan API key'),
                            icon: Icon(
                              _revealedApiKeys.contains(index)
                                  ? LucideIcons.eyeOff
                                  : LucideIcons.eye,
                              size: 18,
                            ),
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints.tightFor(
                              width: 34,
                              height: 34,
                            ),
                          ),
                          IconButton(
                            key: ValueKey(
                              'settings-gemini-api-key-copy-$index',
                            ),
                            onPressed: () => _copySavedApiKey(index),
                            tooltip: _text(
                              'Copy API key ${index + 1}',
                              'Salin API key ${index + 1}',
                            ),
                            icon: const Icon(LucideIcons.copy, size: 18),
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints.tightFor(
                              width: 34,
                              height: 34,
                            ),
                          ),
                          IconButton(
                            key: ValueKey(
                              'settings-gemini-api-key-edit-$index',
                            ),
                            onPressed: () => _editApiKey(index),
                            tooltip: _text(
                              'Edit API key ${index + 1}',
                              'Edit API key ${index + 1}',
                            ),
                            icon: const Icon(LucideIcons.pencil, size: 18),
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints.tightFor(
                              width: 34,
                              height: 34,
                            ),
                          ),
                          IconButton(
                            key: ValueKey(
                              index == 0
                                  ? 'settings-gemini-api-key-delete'
                                  : 'settings-gemini-api-key-delete-$index',
                            ),
                            onPressed: () => _deleteApiKey(index),
                            tooltip: _text(
                              'Delete API key ${index + 1}',
                              'Hapus API key ${index + 1}',
                            ),
                            icon: Icon(
                              LucideIcons.trash2,
                              size: 18,
                              color: Theme.of(context).colorScheme.error,
                            ),
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints.tightFor(
                              width: 34,
                              height: 34,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
        ],
        _IOSSectionLabel(
          _editingApiKeyIndex == null
              ? _text('ADD API KEY', 'TAMBAH API KEY')
              : _text('EDIT API KEY', 'EDIT API KEY'),
        ),
        const SizedBox(height: 12),
        _IOSCard(
          key: const ValueKey('settings-gemini-api-card'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _text(
                    'Stored encrypted on this device. Chat content is sent directly to Google Gemini.',
                    'Disimpan terenkripsi di perangkat ini. Isi chat dikirim langsung ke Google Gemini.',
                  ),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('settings-gemini-api-key-input'),
                  controller: _apiKeyController,
                  obscureText: !_apiKeyVisible,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.visiblePassword,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    hintText: 'Paste your API key...',
                    suffixIcon: IconButton(
                      key: const ValueKey('settings-gemini-api-key-reveal'),
                      tooltip: _apiKeyVisible
                          ? _text('Hide API key', 'Sembunyikan API key')
                          : _text('Show API key', 'Tampilkan API key'),
                      onPressed: () =>
                          setState(() => _apiKeyVisible = !_apiKeyVisible),
                      icon: Icon(
                        _apiKeyVisible ? LucideIcons.eyeOff : LucideIcons.eye,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    if (_editingApiKeyIndex != null) ...[
                      Expanded(
                        child: OutlinedButton(
                          key: const ValueKey(
                            'settings-gemini-api-key-cancel-edit',
                          ),
                          onPressed: _cancelApiKeyEdit,
                          child: Text(_text('Cancel', 'Batal')),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('settings-gemini-api-key-save'),
                        onPressed: _isSavingApiKey ? null : _saveApiKey,
                        child: Text(
                          _isSavingApiKey
                              ? _text('Saving...', 'Menyimpan...')
                              : _editingApiKeyIndex == null
                              ? _text('Add API key', 'Tambahkan API key')
                              : _text('Save changes', 'Simpan perubahan'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          _text(
            'No chat data is sent to a Cheya server. Google receives the messages and API key required for Gemini.',
            'Data chat tidak dikirim ke server Cheya. Google menerima pesan dan API key yang diperlukan Gemini.',
          ),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 12,
          ),
        ),
      ],
    );
  }

  Widget _dataSettings() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        _IOSSectionLabel(_text('LOCAL DATA', 'DATA LOKAL')),
        const SizedBox(height: 12),
        _IOSCard(
          key: const ValueKey('settings-message-database-preview'),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _text('Message database', 'Database pesan'),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '${_storedMessages.length}',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 300),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                  child: _isLoadingMessages
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.all(18),
                            child: CupertinoActivityIndicator(),
                          ),
                        )
                      : SingleChildScrollView(
                          scrollDirection: Axis.vertical,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SelectableText(
                              const JsonEncoder.withIndent('  ').convert(
                                _storedMessages
                                    .map((message) => message.toMap())
                                    .toList(),
                              ),
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.onSurface,
                                fontFamily: 'monospace',
                                fontSize: 11,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        _ConfigureSetting(
          key: const ValueKey('settings-export-messages'),
          label: _text('Export messages', 'Ekspor pesan'),
          subtitle: _text(
            'Save a JSON backup of your local chat history',
            'Simpan cadangan JSON riwayat chat lokal',
          ),
          icon: LucideIcons.upload,
          onTap: _exportMessages,
        ),
        const SizedBox(height: 10),
        _ConfigureSetting(
          key: const ValueKey('settings-import-messages'),
          label: _text('Import messages', 'Impor pesan'),
          subtitle: _text(
            'Restore history from a CheyaVerse JSON backup',
            'Pulihkan riwayat dari cadangan JSON CheyaVerse',
          ),
          icon: LucideIcons.download,
          onTap: _importMessages,
        ),
        const SizedBox(height: 10),
        _ConfigureSetting(
          key: const ValueKey('settings-delete-all-messages'),
          label: _text('Delete all messages', 'Hapus semua pesan'),
          subtitle: _text(
            'Permanently remove chat history from this device',
            'Hapus permanen riwayat chat dari perangkat ini',
          ),
          icon: LucideIcons.trash2,
          onTap: _deleteAllMessages,
        ),
      ],
    );
  }
}

class _GeminiApiHelpScreen extends StatelessWidget {
  const _GeminiApiHelpScreen({required this.appPreferences});

  final AppPreferences appPreferences;

  String _text(BuildContext context, String english, String indonesian) =>
      appText(context, english, indonesian);

  Future<void> _toggleLanguage(BuildContext context) async {
    final nextLanguage = appPreferences.language == AppLanguage.english
        ? AppLanguage.indonesian
        : AppLanguage.english;
    try {
      await appPreferences.setLanguage(nextLanguage);
    } catch (error) {
      if (context.mounted) {
        showAppToast(
          context,
          '${_text(context, 'Could not change language', 'Bahasa gagal diubah')}: $error',
        );
      }
    }
  }

  Future<void> _openApiKeyPage(BuildContext context) async {
    final uri = Uri.https('aistudio.google.com', '/app/apikey');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
        context.mounted) {
      showAppToast(
        context,
        _text(
          context,
          'Could not open Google AI Studio',
          'Google AI Studio gagal dibuka',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appPreferences,
      builder: (context, _) {
        final colors = Theme.of(context).colorScheme;
        final nextLanguage = appPreferences.language == AppLanguage.english
            ? 'ID'
            : 'EN';
        final steps = [
          (
            title: _text(
              context,
              'Open Google AI Studio',
              'Buka Google AI Studio',
            ),
            description: _text(
              context,
              'Sign in with your Google account and open the API key page.',
              'Masuk dengan akun Google lalu buka halaman API key.',
            ),
          ),
          (
            title: _text(context, 'Create an API key', 'Buat API key'),
            description: _text(
              context,
              'Choose a Google Cloud project, create a key, and copy it. Keep the key private.',
              'Pilih project Google Cloud, buat key, lalu salin. Jangan bagikan key ini.',
            ),
          ),
          (
            title: _text(
              context,
              'Add it in Configure',
              'Tambahkan di Configure',
            ),
            description: _text(
              context,
              'Return to this app, paste the key into the field, then tap Add API key. Use the eye button to check it before saving.',
              'Kembali ke aplikasi, tempel key ke kolom, lalu tekan Tambahkan API key. Gunakan tombol mata untuk memeriksa sebelum menyimpan.',
            ),
          ),
          (
            title: _text(
              context,
              'Add a backup key (optional)',
              'Tambahkan key cadangan (opsional)',
            ),
            description: _text(
              context,
              'You can save more than one key. If a key fails, chat will automatically try another saved key.',
              'Kamu bisa menyimpan lebih dari satu key. Jika satu key gagal, chat otomatis mencoba key tersimpan lainnya.',
            ),
          ),
        ];
        return Scaffold(
          backgroundColor: colors.surfaceContainerLowest,
          appBar: CupertinoNavigationBar(
            backgroundColor: colors.surfaceContainerLowest,
            border: null,
            leading: Transform.translate(
              offset: const Offset(-13, 0),
              child: CupertinoButton(
                padding: EdgeInsets.zero,
                onPressed: () => Navigator.of(context).maybePop(),
                child: const Icon(
                  CupertinoIcons.back,
                  color: Color(0xFF007AFF),
                  size: 27,
                ),
              ),
            ),
            middle: Text(
              _text(context, 'Gemini API Help', 'Bantuan API Gemini'),
              style: TextStyle(
                color: colors.onSurface,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            trailing: CupertinoButton(
              key: const ValueKey('settings-gemini-help-language-toggle'),
              padding: EdgeInsets.zero,
              onPressed: () => _toggleLanguage(context),
              child: Text(
                nextLanguage,
                style: const TextStyle(
                  color: Color(0xFF007AFF),
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Text(
                _text(
                  context,
                  'Connect your own Gemini API key to start chatting.',
                  'Hubungkan API key Gemini milikmu untuk mulai chat.',
                ),
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 16),
              for (var index = 0; index < steps.length; index++) ...[
                _IOSCard(
                  key: ValueKey('settings-gemini-help-step-$index'),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CircleAvatar(
                          radius: 14,
                          backgroundColor: colors.primaryContainer,
                          child: Text(
                            '${index + 1}',
                            style: TextStyle(
                              color: colors.onPrimaryContainer,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                steps[index].title,
                                style: TextStyle(
                                  color: colors.onSurface,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                steps[index].description,
                                style: TextStyle(
                                  color: colors.onSurfaceVariant,
                                  fontSize: 13,
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              FilledButton.icon(
                key: const ValueKey('settings-gemini-help-open-ai-studio'),
                onPressed: () => _openApiKeyPage(context),
                icon: const Icon(LucideIcons.externalLink, size: 18),
                label: Text(
                  _text(
                    context,
                    'Open Google AI Studio',
                    'Buka Google AI Studio',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _text(
                  context,
                  'Your key is stored encrypted on this device and is sent directly to Google. Cheya does not receive your key or chat history.',
                  'Key disimpan terenkripsi di perangkat ini dan dikirim langsung ke Google. Cheya tidak menerima key atau riwayat chat kamu.',
                ),
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _IOSSectionLabel extends StatelessWidget {
  const _IOSSectionLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.6,
      ),
    );
  }
}

class _SettingsCategoryTile extends StatelessWidget {
  const _SettingsCategoryTile({
    required this.category,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final _SettingsCategory category;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _IOSCard(
      key: ValueKey('settings-category-${category.name}'),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: SizedBox(
          height: 80,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                SizedBox(
                  width: 36,
                  height: 36,
                  child: Icon(
                    key: const ValueKey('settings-category-icon'),
                    category.icon,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  LucideIcons.chevronRight,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LegalSettingsTile extends StatelessWidget {
  const _LegalSettingsTile({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _IOSCard(
      child: ListTile(
        onTap: onTap,
        minVerticalPadding: 8,
        leading: SizedBox(
          width: 36,
          height: 36,
          child: Center(
            child: Icon(
              icon,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              size: 22,
            ),
          ),
        ),
        title: Text(
          label,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        trailing: Icon(
          LucideIcons.chevronRight,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          size: 20,
        ),
        minLeadingWidth: 36,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      ),
    );
  }
}

class _ConfigureSetting extends StatelessWidget {
  const _ConfigureSetting({
    super.key,
    required this.label,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _IOSCard(
      child: ListTile(
        onTap: onTap,
        minVerticalPadding: 8,
        leading: SizedBox(
          width: 36,
          height: 36,
          child: Center(
            child: Icon(
              key: ValueKey('settings-configure-icon-$label'),
              icon,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              size: 22,
            ),
          ),
        ),
        title: Text(
          label,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 13,
          ),
        ),
        trailing: Icon(
          LucideIcons.chevronRight,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          size: 20,
        ),
        minLeadingWidth: 36,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      ),
    );
  }
}

class _IOSCard extends StatelessWidget {
  const _IOSCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}
