import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

abstract interface class ProfileNameStore {
  Future<String?> readName();
  Future<void> writeName(String name);
  Future<Map<String, String>> readPromptSettings();
  Future<void> writePromptSettings({
    required String communicationStyle,
    required String responsePreferences,
    required String personalContext,
  });
  Future<void> clearName();
}

class SqliteProfileNameStore implements ProfileNameStore {
  SqliteProfileNameStore({Future<Database> Function()? openDatabase})
    : _openDatabase = openDatabase ?? _openDefaultDatabase;

  final Future<Database> Function() _openDatabase;
  Future<Database>? _database;

  static Future<Database> _openDefaultDatabase() async {
    final databasesPath = await getDatabasesPath();
    return openDatabase(
      path.join(databasesPath, 'cheya_profile.db'),
      version: 2,
      onCreate: (database, version) async {
        await database.execute('''
          CREATE TABLE profile (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            display_name TEXT NOT NULL,
            communication_style TEXT NOT NULL DEFAULT '',
            response_preferences TEXT NOT NULL DEFAULT '',
            personal_context TEXT NOT NULL DEFAULT ''
          )
        ''');
      },
      onUpgrade: (database, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await database.execute(
            "ALTER TABLE profile ADD COLUMN communication_style TEXT NOT NULL DEFAULT ''",
          );
          await database.execute(
            "ALTER TABLE profile ADD COLUMN response_preferences TEXT NOT NULL DEFAULT ''",
          );
          await database.execute(
            "ALTER TABLE profile ADD COLUMN personal_context TEXT NOT NULL DEFAULT ''",
          );
        }
      },
    );
  }

  Future<Database> get _db => _database ??= _openDatabase();

  @override
  Future<String?> readName() async {
    final rows = await (await _db).query(
      'profile',
      columns: ['display_name'],
      where: 'id = ?',
      whereArgs: [1],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['display_name']! as String;
  }

  @override
  Future<void> writeName(String name) async {
    await (await _db).rawInsert(
      'INSERT INTO profile (id, display_name) VALUES (1, ?) '
      'ON CONFLICT(id) DO UPDATE SET display_name = excluded.display_name',
      [name],
    );
  }

  @override
  Future<Map<String, String>> readPromptSettings() async {
    final rows = await (await _db).query(
      'profile',
      columns: [
        'communication_style',
        'response_preferences',
        'personal_context',
      ],
      where: 'id = ?',
      whereArgs: [1],
      limit: 1,
    );
    if (rows.isEmpty) return const {};
    final row = rows.single;
    return {
      'communication_style': row['communication_style']! as String,
      'response_preferences': row['response_preferences']! as String,
      'personal_context': row['personal_context']! as String,
    };
  }

  @override
  Future<void> writePromptSettings({
    required String communicationStyle,
    required String responsePreferences,
    required String personalContext,
  }) async {
    await (await _db).rawInsert(
      'INSERT INTO profile (id, display_name, communication_style, '
      'response_preferences, personal_context) VALUES (1, \'\', ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'communication_style = excluded.communication_style, '
      'response_preferences = excluded.response_preferences, '
      'personal_context = excluded.personal_context',
      [communicationStyle, responsePreferences, personalContext],
    );
  }

  @override
  Future<void> clearName() async {
    await (await _db).delete('profile', where: 'id = ?', whereArgs: [1]);
  }
}

enum AppLanguage {
  english('English', 'en'),
  indonesian('Bahasa Indonesia', 'id');

  const AppLanguage(this.label, this.languageCode);

  final String label;
  final String languageCode;
}

class AppPreferences extends ChangeNotifier {
  AppPreferences({
    this.themeMode = ThemeMode.system,
    this.language = AppLanguage.english,
    this.displayName = '',
    ProfileNameStore? profileNameStore,
  }) : _profileNameStore = profileNameStore ?? SqliteProfileNameStore();

  static const _themeKey = 'app.themeMode';
  static const _languageKey = 'app.language';
  static const _displayNameKey = 'profile.displayName';

  ThemeMode themeMode;
  AppLanguage language;
  String displayName;
  String communicationStyle = '';
  String responsePreferences = '';
  String personalContext = '';
  final ProfileNameStore _profileNameStore;
  SharedPreferences? _storage;
  bool _isLoaded = false;

  Future<void> load() async {
    if (_isLoaded) return;
    final storage = await SharedPreferences.getInstance();
    _storage = storage;
    themeMode = ThemeMode.values.firstWhere(
      (mode) => mode.name == storage.getString(_themeKey),
      orElse: () => ThemeMode.system,
    );
    language = AppLanguage.values.firstWhere(
      (value) => value.name == storage.getString(_languageKey),
      orElse: () => AppLanguage.english,
    );
    final storedName = await _profileNameStore.readName();
    final storedPrompts = await _profileNameStore.readPromptSettings();
    communicationStyle = storedPrompts['communication_style'] ?? '';
    responsePreferences = storedPrompts['response_preferences'] ?? '';
    personalContext = storedPrompts['personal_context'] ?? '';
    final legacyName = storage.getString(_displayNameKey);
    if (storedName == null && legacyName != null) {
      await _profileNameStore.writeName(legacyName.trim());
      await storage.remove(_displayNameKey);
      displayName = legacyName.trim();
    } else {
      displayName = storedName ?? '';
    }
    _isLoaded = true;
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode value) async {
    await (_storage ??= await SharedPreferences.getInstance()).setString(
      _themeKey,
      value.name,
    );
    themeMode = value;
    notifyListeners();
  }

  Future<void> setLanguage(AppLanguage value) async {
    await (_storage ??= await SharedPreferences.getInstance()).setString(
      _languageKey,
      value.name,
    );
    language = value;
    notifyListeners();
  }

  Future<void> setDisplayName(String value) async {
    final normalized = value.trim();
    await _profileNameStore.writeName(normalized);
    await (_storage ??= await SharedPreferences.getInstance()).remove(
      _displayNameKey,
    );
    displayName = normalized;
    notifyListeners();
  }

  Future<void> setAiPromptSettings({
    required String communicationStyle,
    required String responsePreferences,
    required String personalContext,
  }) async {
    final normalizedStyle = communicationStyle.trim();
    final normalizedResponse = responsePreferences.trim();
    final normalizedContext = personalContext.trim();
    await _profileNameStore.writePromptSettings(
      communicationStyle: normalizedStyle,
      responsePreferences: normalizedResponse,
      personalContext: normalizedContext,
    );
    this.communicationStyle = normalizedStyle;
    this.responsePreferences = normalizedResponse;
    this.personalContext = normalizedContext;
    notifyListeners();
  }

  Future<void> resetAppPreferences() async {
    final storage = _storage ??= await SharedPreferences.getInstance();
    await storage.setString(_themeKey, ThemeMode.system.name);
    await storage.setString(_languageKey, AppLanguage.english.name);
    themeMode = ThemeMode.system;
    language = AppLanguage.english;
    notifyListeners();
  }

  Future<void> clearPersonalData() async {
    final storage = _storage ??= await SharedPreferences.getInstance();
    await storage.remove(_displayNameKey);
    await _profileNameStore.clearName();
    displayName = '';
    communicationStyle = '';
    responsePreferences = '';
    personalContext = '';
    notifyListeners();
  }
}
