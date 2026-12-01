import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cheya_app/app_preferences.dart';
import 'package:cheya_app/app_toast.dart';
import 'package:cheya_app/chat_backend.dart';
import 'package:cheya_app/legal_page.dart';
import 'package:cheya_app/media_picker.dart';
import 'package:cheya_app/main.dart';
import 'package:cheya_app/settings_page.dart';

Future<void> _enterPin(WidgetTester tester, String pin) async {
  for (final digit in pin.split('')) {
    await tester.tap(find.byKey(ValueKey('pin-digit-$digit')));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

CheyaApp _testApp({
  UriLauncher? uriLauncher,
  Future<bool> Function()? authenticateBiometrics,
}) {
  return CheyaApp(
    uriLauncher: uriLauncher ?? (_) async => true,
    isBiometricsAvailable: () async => true,
    authenticateBiometrics: authenticateBiometrics ?? () async => false,
    chatMessageStore: _FakeChatMessageStore(),
    apiKeyStore: _FakeGeminiApiKeyStore(),
    geminiChatService: _FakeGeminiChatService(),
    appPreferences: _testPreferences(),
  );
}

RoomChatScreen _testRoomChatWithFakeServices() => RoomChatScreen(
  onReportProblem: (_) {},
  chatMessageStore: _FakeChatMessageStore(),
  apiKeyStore: _FakeGeminiApiKeyStore(),
  geminiChatService: _FakeGeminiChatService(),
);

class _MemoryProfileNameStore implements ProfileNameStore {
  String? name;
  final prompts = <String, String>{};

  @override
  Future<String?> readName() async => name;

  @override
  Future<void> writeName(String value) async => name = value;

  @override
  Future<Map<String, String>> readPromptSettings() async =>
      Map<String, String>.of(prompts);

  @override
  Future<void> writePromptSettings({
    required String communicationStyle,
    required String responsePreferences,
    required String personalContext,
  }) async {
    prompts
      ..['communication_style'] = communicationStyle
      ..['response_preferences'] = responsePreferences
      ..['personal_context'] = personalContext;
  }

  @override
  Future<void> clearName() async {
    name = null;
    prompts.clear();
  }
}

AppPreferences _testPreferences([_MemoryProfileNameStore? store]) =>
    AppPreferences(profileNameStore: store ?? _MemoryProfileNameStore());

class _FakeChatMessageStore implements ChatMessageStore {
  final messages = <ChatMessageRecord>[];
  Completer<List<ChatMessageRecord>>? loadCompleter;
  Object? insertFailure;
  Object? saveFailure;
  Object? deleteFailure;

  @override
  Future<List<ChatMessageRecord>> getMessages() async {
    final loadedMessages = loadCompleter == null
        ? List<ChatMessageRecord>.of(messages)
        : await loadCompleter!.future;
    return loadedMessages..sort((first, second) {
      final timestamp = first.createdAtUtc.compareTo(second.createdAtUtc);
      return timestamp != 0 ? timestamp : first.id.compareTo(second.id);
    });
  }

  @override
  Future<void> insertUserMessage(ChatMessageRecord message) async {
    if (insertFailure case final error?) throw error;
    if (messages.any((stored) => stored.id == message.id)) {
      throw StateError('Message already exists.');
    }
    messages.add(message);
  }

  @override
  Future<void> insertStreamingAiMessage(ChatMessageRecord message) async {
    if (messages.any((stored) => stored.id == message.id)) {
      throw StateError('AI message already exists.');
    }
    messages.add(message);
  }

  @override
  Future<void> appendStreamingAiMessage(String id, String content) async {
    final index = messages.indexWhere((message) => message.id == id);
    if (index < 0) throw StateError('AI message was not found.');
    final message = messages[index];
    messages[index] = ChatMessageRecord(
      id: message.id,
      role: message.role,
      type: message.type,
      content: message.content + content,
      timestamp: message.timestamp,
      createdAtUtc: message.createdAtUtc,
    );
  }

  @override
  Future<void> deleteMessage(String id) async {
    if (deleteFailure case final error?) throw error;
    final exists = messages.any((message) => message.id == id);
    messages.removeWhere((message) => message.id == id);
    if (!exists) throw StateError('Message was not found.');
  }

  @override
  Future<void> saveExchange(
    ChatMessageRecord userMessage,
    ChatMessageRecord aiMessage,
  ) async {
    if (saveFailure case final error?) throw error;
    messages.removeWhere((message) => message.id == userMessage.id);
    messages.add(userMessage);
    messages.removeWhere((message) => message.id == aiMessage.id);
    messages.add(aiMessage);
  }

  @override
  Future<void> replaceMessages(List<ChatMessageRecord> newMessages) async {
    messages
      ..clear()
      ..addAll(newMessages);
  }

  @override
  Future<void> deleteAllMessages() async => messages.clear();
}

class _FakeGeminiApiKeyStore implements GeminiApiKeyListStore {
  List<String> apiKeys = ['test-api-key'];
  Object? readFailure;

  String? get apiKey => apiKeys.isEmpty ? null : apiKeys.first;
  set apiKey(String? value) => apiKeys = value == null ? [] : [value];

  @override
  Future<String?> read() async {
    if (readFailure case final error?) throw error;
    return apiKey;
  }

  @override
  Future<List<String>> readAll() async {
    if (readFailure case final error?) throw error;
    return List<String>.of(apiKeys);
  }

  @override
  Future<void> write(String value) async => apiKeys = [value];

  @override
  Future<void> writeAll(List<String> value) async =>
      apiKeys = List<String>.of(value);

  @override
  Future<void> delete() async => apiKeys = [];
}

class _FakeGeminiChatService
    implements GeminiChatService, GeminiStreamingChatService {
  int requestCount = 0;
  String reply = 'AI reply';
  GeminiVoiceNoteResponse voiceReply = const GeminiVoiceNoteResponse(
    transcript: 'Spoken voice note',
    reply: 'Voice reply',
  );
  Object? requestFailure;
  final failuresByApiKey = <String, Object>{};
  final attemptedApiKeys = <String>[];
  final requests = <List<ChatMessageRecord>>[];
  final voiceRequests = <({List<int> bytes, String mimeType})>[];
  final requestUserNames = <String>[];
  final requestCommunicationStyles = <String>[];
  final requestResponsePreferences = <String>[];
  final requestPersonalContexts = <String>[];
  List<String> streamedChunks = ['AI reply'];
  Future<void> Function(String chunk)? onStreamChunk;

  @override
  Future<String> generateReply({
    required String apiKey,
    required List<ChatMessageRecord> conversation,
    String userName = '',
    String communicationStyle = '',
    String responsePreferences = '',
    String personalContext = '',
  }) async {
    requestCount++;
    attemptedApiKeys.add(apiKey);
    requests.add(List<ChatMessageRecord>.of(conversation));
    requestUserNames.add(userName);
    requestCommunicationStyles.add(communicationStyle);
    requestResponsePreferences.add(responsePreferences);
    requestPersonalContexts.add(personalContext);
    if (failuresByApiKey.containsKey(apiKey)) {
      throw failuresByApiKey[apiKey]!;
    }
    if (requestFailure case final error?) throw error;
    return reply;
  }

  @override
  Future<String> generateReplyStream({
    required String apiKey,
    required List<ChatMessageRecord> conversation,
    required Future<void> Function(String chunk) onChunk,
    String userName = '',
    String communicationStyle = '',
    String responsePreferences = '',
    String personalContext = '',
  }) async {
    requestCount++;
    attemptedApiKeys.add(apiKey);
    requests.add(List<ChatMessageRecord>.of(conversation));
    requestUserNames.add(userName);
    requestCommunicationStyles.add(communicationStyle);
    requestResponsePreferences.add(responsePreferences);
    requestPersonalContexts.add(personalContext);
    if (failuresByApiKey.containsKey(apiKey)) {
      throw failuresByApiKey[apiKey]!;
    }
    if (requestFailure case final error?) throw error;
    final chunks = streamedChunks.isEmpty ? [reply] : streamedChunks;
    for (final chunk in chunks) {
      await onChunk(chunk);
      await onStreamChunk?.call(chunk);
    }
    return chunks.join();
  }

  @override
  Future<GeminiVoiceNoteResponse> generateVoiceNoteReply({
    required String apiKey,
    required List<ChatMessageRecord> conversation,
    required List<int> audioBytes,
    required String mimeType,
    String userName = '',
    String communicationStyle = '',
    String responsePreferences = '',
    String personalContext = '',
  }) async {
    requestCount++;
    attemptedApiKeys.add(apiKey);
    requests.add(List<ChatMessageRecord>.of(conversation));
    requestUserNames.add(userName);
    requestCommunicationStyles.add(communicationStyle);
    requestResponsePreferences.add(responsePreferences);
    requestPersonalContexts.add(personalContext);
    voiceRequests.add((bytes: List<int>.of(audioBytes), mimeType: mimeType));
    if (failuresByApiKey.containsKey(apiKey)) {
      throw failuresByApiKey[apiKey]!;
    }
    if (requestFailure case final error?) throw error;
    return voiceReply;
  }
}

class _FakeVoiceNoteRecorder implements VoiceNoteRecorder {
  String? recordingPath;
  int cancelCount = 0;
  bool permissionGranted = true;

  @override
  Future<bool> hasPermission() async => permissionGranted;

  @override
  Future<void> start(String path) async {
    recordingPath = path;
  }

  @override
  Stream<double> amplitudeStream() => const Stream<double>.empty();

  @override
  Future<String?> stop() async => recordingPath;

  @override
  Future<void> cancel() async {
    cancelCount += 1;
  }

  @override
  Future<void> dispose() async {}
}

class _FakeVoiceNoteFileStore implements VoiceNoteFileStore {
  _FakeVoiceNoteFileStore(this.recorder);

  final _FakeVoiceNoteRecorder recorder;
  bool deleted = false;

  @override
  Future<bool> exists(String path) async =>
      path == recorder.recordingPath && !deleted;

  @override
  Future<int> length(String path) async =>
      path == recorder.recordingPath ? 4 : 0;

  @override
  Future<List<int>> readBytes(String path) async => [1, 2, 3, 4];

  @override
  Future<void> delete(String path) async {
    if (path == recorder.recordingPath) deleted = true;
  }
}

class _FakeVoiceNotePlayer implements VoiceNotePlayer {
  final _playerStates = StreamController<PlayerState>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  PlayerState _state = PlayerState.stopped;
  String? playedPath;
  final playedPaths = <String>[];
  final seekPositions = <Duration>[];

  @override
  PlayerState get state => _state;

  @override
  Stream<PlayerState> get onPlayerStateChanged => _playerStates.stream;

  @override
  Stream<Duration> get onPositionChanged => _positions.stream;

  @override
  Future<void> play(String path) async {
    playedPath = path;
    playedPaths.add(path);
    _state = PlayerState.playing;
    _playerStates.add(_state);
  }

  @override
  Future<void> pause() async {
    _state = PlayerState.paused;
    _playerStates.add(_state);
  }

  @override
  Future<void> resume() async {
    _state = PlayerState.playing;
    _playerStates.add(_state);
  }

  @override
  Future<void> stop() async {
    _state = PlayerState.stopped;
    _playerStates.add(_state);
  }

  @override
  Future<void> seek(Duration position) async {
    seekPositions.add(position);
    _positions.add(position);
  }

  void emitPosition(Duration position) => _positions.add(position);

  void completePlayback() {
    _state = PlayerState.completed;
    _playerStates.add(_state);
  }

  @override
  Future<void> dispose() async {
    await _playerStates.close();
    await _positions.close();
  }
}

Future<void> _pumpVoiceRecording(WidgetTester tester) async {
  for (var index = 0; index < 10; index++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _recordAndSendVoiceNote(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('composer-mic-button')));
  await tester.pump();
  await _pumpVoiceRecording(tester);
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 1100)),
  );
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('voice-recording-send-button')));
  await tester.pump();
  await tester.pumpAndSettle();
}

Future<void> _pumpCheyaApp(WidgetTester tester, [CheyaApp? app]) async {
  await tester.pumpWidget(app ?? _testApp());
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('legacy profile name migrates into the local profile store', () async {
    SharedPreferences.setMockInitialValues({
      'profile.displayName': 'Legacy Cheya',
    });
    final profileStore = _MemoryProfileNameStore();
    final preferences = _testPreferences(profileStore);
    await preferences.load();

    expect(preferences.displayName, 'Legacy Cheya');
    expect(await profileStore.readName(), 'Legacy Cheya');
    expect(
      (await SharedPreferences.getInstance()).getString('profile.displayName'),
      isNull,
    );
    preferences.dispose();
  });

  testWidgets('a fresh launch shows the branded splash while loading', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_testApp());

    expect(find.byKey(const ValueKey('app-splash-logo')), findsOneWidget);
    expect(find.text('from'), findsOneWidget);
    expect(find.byKey(const ValueKey('app-splash-brand')), findsOneWidget);
    final logoCenter = tester.getCenter(
      find.byKey(const ValueKey('app-splash-logo')),
    );
    final brandCenter = tester.getCenter(
      find.byKey(const ValueKey('app-splash-brand')),
    );
    expect(logoCenter.dy, closeTo(400, 40));
    expect(brandCenter.dy, greaterThan(680));
    expect(find.text('Enter your PIN'), findsNothing);
    expect(
      tester.getSize(find.byKey(const ValueKey('app-splash-logo'))).width,
      132,
    );
    await tester.pumpAndSettle();

    expect(find.text('Enter your PIN'), findsOneWidget);
    expect(find.byKey(const ValueKey('pin-digit-1')), findsOneWidget);
    expect(find.text('Your chat room'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('startup opens authentication without a fixed splash wait', (
    tester,
  ) async {
    final app = CheyaApp(
      uriLauncher: (_) async => true,
      isBiometricsAvailable: () async => false,
      authenticateBiometrics: () async => false,
      appPreferences: _testPreferences(),
    );
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();

    expect(find.text('Enter your PIN'), findsOneWidget);
    expect(find.byKey(const ValueKey('app-splash-logo')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Indonesian preference translates app navigation and pages', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({'app.language': 'indonesian'});
    final app = CheyaApp(
      uriLauncher: (_) async => true,
      isBiometricsAvailable: () async => false,
      authenticateBiometrics: () async => false,
      appPreferences: _testPreferences(),
    );
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();

    expect(find.text('Masukkan PIN'), findsOneWidget);
    await _enterPin(tester, '221208');
    expect(find.text('Ruang chat kamu'), findsOneWidget);
    expect(find.text('Message...'), findsOneWidget);
    await tester.tap(find.byTooltip('Tambah lampiran'));
    await tester.pumpAndSettle();
    expect(find.text('Kamera'), findsOneWidget);
    expect(find.text('Foto'), findsOneWidget);
    expect(find.text('File'), findsOneWidget);
    await tester.tapAt(const Offset(350, 600));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Pengaturan'));
    await tester.pumpAndSettle();
    expect(find.text('Pengaturan'), findsOneWidget);
    await tester.tap(find.text('Umum'));
    await tester.pumpAndSettle();
    expect(find.text('Bahasa'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-privacy-policy')));
    await tester.pumpAndSettle();
    expect(find.text('Kebijakan Privasi'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Penyimpanan pribadi'), 240);
    expect(find.text('Penyimpanan pribadi'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fits a compact Android screen without layout overflow', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _pumpCheyaApp(tester);

    expect(find.text('Enter your PIN'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PIN keypad stays hidden until biometric is cancelled', (
    tester,
  ) async {
    await tester.pumpWidget(_testApp());
    await tester.pump(const Duration(milliseconds: 1400));

    expect(
      tester.getSize(find.byKey(const ValueKey('pin-page-logo'))).width,
      84,
    );
    expect(find.text('Authentication required'), findsOneWidget);
    expect(find.text('Enter your PIN'), findsNothing);
    expect(find.byKey(const ValueKey('pin-digit-1')), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.pumpAndSettle();

    expect(find.text('Enter your PIN'), findsOneWidget);
    expect(find.byKey(const ValueKey('pin-digit-1')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('pin-fingerprint-button')),
      findsOneWidget,
    );
    for (final digit in ['2', '2', '1']) {
      await tester.tap(find.byKey(ValueKey('pin-digit-$digit')));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('pin-code-display')), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.byKey(const ValueKey('pin-delete-button')));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fingerprint authentication starts automatically on PIN page', (
    tester,
  ) async {
    var authenticationAttempts = 0;
    await _pumpCheyaApp(
      tester,
      _testApp(
        authenticateBiometrics: () async {
          authenticationAttempts += 1;
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(authenticationAttempts, 1);
    expect(find.text('Your chat room'), findsOneWidget);
    expect(find.text('Meet your ideas\nwhere they are.'), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PIN page exposes a manual fingerprint action', (tester) async {
    var authenticationAttempts = 0;
    await _pumpCheyaApp(
      tester,
      _testApp(
        authenticateBiometrics: () async {
          authenticationAttempts += 1;
          return false;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Enter your PIN'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('pin-fingerprint-button')),
    );
    await tester.tap(find.byKey(const ValueKey('pin-fingerprint-button')));
    await tester.pumpAndSettle();

    expect(authenticationAttempts, 2);
    expect(find.text('Enter your PIN'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a first-time user opens chat directly after PIN', (
    tester,
  ) async {
    await _pumpCheyaApp(tester);
    await tester.pumpAndSettle();
    expect(find.text('Continue'), findsNothing);
    await _enterPin(tester, '221208');

    expect(find.text('Your chat room'), findsOneWidget);
    expect(find.text('Meet your ideas\nwhere they are.'), findsNothing);
    expect(find.text('Open your chat'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an invalid PIN remains on the PIN screen', (tester) async {
    await _pumpCheyaApp(tester);
    final titlePosition = tester.getCenter(
      find.byKey(const ValueKey('pin-page-title')),
    );
    final codePosition = tester.getCenter(
      find.byKey(const ValueKey('pin-code-display')),
    );
    await _enterPin(tester, '000000');

    expect(find.text('Incorrect access PIN.'), findsOneWidget);
    expect(find.byKey(const ValueKey('pin-error-toast')), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(const ValueKey('pin-page-title'))),
      titlePosition,
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('pin-code-display'))),
      codePosition,
    );
    final toast = tester.widget<Material>(
      find.byKey(const ValueKey('pin-error-toast')),
    );
    expect(toast.color, Colors.white);
    expect(toast.shape, isA<StadiumBorder>());
    final toastRect = tester.getRect(
      find.byKey(const ValueKey('pin-error-toast')),
    );
    final toastTextRect = tester.getRect(find.text('Incorrect access PIN.'));
    expect(toastTextRect.left, greaterThanOrEqualTo(toastRect.left));
    expect(toastTextRect.right, lessThanOrEqualTo(toastRect.right));
    expect(toastTextRect.width, greaterThan(100));
    expect(find.text('Continue'), findsNothing);
    expect(find.text('Enter your PIN'), findsOneWidget);
    expect(find.text('Your chat room'), findsNothing);
    expect(find.byTooltip('Delete last digit'), findsNothing);
    await tester.longPress(find.byKey(const ValueKey('pin-digit-1')));
    await tester.pumpAndSettle();
    expect(find.byType(Tooltip), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PIN opens chat with browser UI for a first-time user', (
    tester,
  ) async {
    await _pumpCheyaApp(tester);
    await _enterPin(tester, '221208');

    expect(find.text('Your chat room'), findsOneWidget);
    expect(find.text('Meet your ideas\nwhere they are.'), findsNothing);
    expect(find.text('Enter your PIN'), findsNothing);
    expect(find.byTooltip('Home'), findsNothing);
    expect(find.byTooltip('Report a problem'), findsOneWidget);
    expect(find.byTooltip('Notifications'), findsOneWidget);
    expect(find.byTooltip('Add attachment'), findsOneWidget);
    expect(find.byTooltip('Visualize'), findsOneWidget);
    expect(find.text('Message...'), findsOneWidget);
    expect(find.text('cheyaverse'), findsOneWidget);
    final brandName = tester.getRect(find.text('cheyaverse'));
    final badge = tester.getRect(
      find.byKey(const ValueKey('chat-header-badge')),
    );
    expect(badge.left - brandName.right, closeTo(2, 0.1));
    final headerSize = tester.getSize(
      find.byKey(const ValueKey('chat-header-capsule')),
    );
    final composerSize = tester.getSize(
      find.byKey(const ValueKey('chat-composer-capsule')),
    );
    expect(headerSize.height, 48);
    expect(composerSize.height, 52);
    final bodyCenterBefore = tester.getCenter(find.text('Your chat room'));
    await tester.tap(find.byTooltip('Notifications'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('chat-notifications-panel')),
      findsOneWidget,
    );
    expect(find.text("You're all caught up."), findsOneWidget);
    final header = tester.getSize(
      find.byKey(const ValueKey('chat-header-capsule')),
    );
    final panel = tester.getSize(
      find.byKey(const ValueKey('chat-notifications-panel')),
    );
    final actions = tester.getSize(
      find.byKey(const ValueKey('chat-header-actions-capsule')),
    );
    expect(panel.width, closeTo(header.width + actions.width + 6, 2));
    expect(panel.height, lessThan(60));
    expect(
      tester.getCenter(find.text('Your chat room')).dy,
      bodyCenterBefore.dy,
    );
    await tester.tapAt(const Offset(190, 450));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('chat-notifications-panel')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings shows personal and configure category pages', (
    tester,
  ) async {
    final apiKeyStore = _FakeGeminiApiKeyStore();
    final profileStore = _MemoryProfileNameStore();
    final appPreferences = _testPreferences(profileStore);
    addTearDown(appPreferences.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScreen(
          apiKeyStore: apiKeyStore,
          appPreferences: appPreferences,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Configure'), findsOneWidget);
    expect(find.text('Personal'), findsOneWidget);
    expect(find.text('General'), findsOneWidget);
    expect(
      find.text('Manage app preferences in focused sections.'),
      findsNothing,
    );
    expect(find.text('Personal profile'), findsNothing);
    for (final category in ['general', 'configure', 'personal']) {
      expect(
        tester
            .getSize(find.byKey(ValueKey('settings-category-$category')))
            .height,
        greaterThanOrEqualTo(70),
      );
    }
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    expect(find.text('PERSONAL INFORMATION'), findsOneWidget);
    expect(find.text('Personal profile'), findsNothing);
    expect(
      find.byKey(const ValueKey('settings-personal-profile-card')),
      findsNothing,
    );

    await tester.enterText(
      find.byKey(const ValueKey('settings-personal-name-input')),
      'Cheya',
    );
    await tester.tap(find.byKey(const ValueKey('settings-personal-name-save')));
    await tester.pumpAndSettle();
    expect(appPreferences.displayName, 'Cheya');
    expect(await profileStore.readName(), 'Cheya');
    expect(
      (await SharedPreferences.getInstance()).getString('profile.displayName'),
      isNull,
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Personal profile'), findsNothing);

    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(CupertinoIcons.back));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Configure'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('settings-gemini-help-button')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('settings-gemini-help-button')));
    await tester.pumpAndSettle();
    expect(find.text('Gemini API Help'), findsOneWidget);
    final languageToggle = find.byKey(
      const ValueKey('settings-gemini-help-language-toggle'),
    );
    expect(find.text('ID'), findsOneWidget);
    await tester.tap(languageToggle);
    await tester.pumpAndSettle();
    expect(appPreferences.language, AppLanguage.indonesian);
    expect(find.text('EN'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('settings-gemini-api-card')),
      findsOneWidget,
    );
    expect(find.text('Paste your API key...'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings-gemini-api-key-input')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('settings-gemini-api-key-input')),
      'second-api-key',
    );
    await tester.tap(
      find.byKey(const ValueKey('settings-gemini-api-key-save')),
    );
    await tester.pumpAndSettle();
    expect(apiKeyStore.apiKeys, ['test-api-key', 'second-api-key']);
    expect(
      find.byKey(const ValueKey('settings-gemini-api-key-1')),
      findsOneWidget,
    );
    final revealButtonRect = tester.getRect(
      find.byKey(const ValueKey('settings-gemini-api-key-reveal-1')),
    );
    final copyButtonRect = tester.getRect(
      find.byKey(const ValueKey('settings-gemini-api-key-copy-1')),
    );
    final editButtonRect = tester.getRect(
      find.byKey(const ValueKey('settings-gemini-api-key-edit-1')),
    );
    final deleteButtonRect = tester.getRect(
      find.byKey(const ValueKey('settings-gemini-api-key-delete-1')),
    );
    expect(revealButtonRect.width, 40);
    expect(copyButtonRect.width, 40);
    expect(editButtonRect.width, 40);
    expect(deleteButtonRect.width, 40);
    expect(copyButtonRect.left, revealButtonRect.right);
    expect(editButtonRect.left, copyButtonRect.right);
    expect(deleteButtonRect.left, editButtonRect.right);
    final clipboardCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') clipboardCalls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey('settings-gemini-api-key-copy-1')),
    );
    await tester.pumpAndSettle();
    expect(clipboardCalls.single.arguments, {'text': 'second-api-key'});
    expect(find.text('API key copied'), findsOneWidget);
    expect(find.textContaining('••••'), findsWidgets);
    await tester.tap(
      find.byKey(const ValueKey('settings-gemini-api-key-reveal-1')),
    );
    await tester.pumpAndSettle();
    expect(find.text('second-api-key'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('settings-gemini-api-key-edit-0')),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('settings-gemini-api-key-input')),
          )
          .controller!
          .text,
      'test-api-key',
    );
    await tester.enterText(
      find.byKey(const ValueKey('settings-gemini-api-key-input')),
      'updated-api-key',
    );
    await tester.tap(
      find.byKey(const ValueKey('settings-gemini-api-key-save')),
    );
    await tester.pumpAndSettle();
    expect(apiKeyStore.apiKeys, ['updated-api-key', 'second-api-key']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Personal settings combine prompts and offer style choices', (
    tester,
  ) async {
    final profileStore = _MemoryProfileNameStore()
      ..prompts['response_preferences'] = 'Keep answers concise.'
      ..prompts['personal_context'] = 'The user has a cat named Luna.';
    final preferences = _testPreferences(profileStore);
    addTearDown(preferences.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScreen(
          appPreferences: preferences,
          apiKeyStore: _FakeGeminiApiKeyStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();

    final promptInput = find.byKey(
      const ValueKey('settings-personal-prompt-input'),
    );
    expect(promptInput, findsOneWidget);
    expect(
      tester.widget<TextField>(promptInput).controller!.text,
      'Keep answers concise.\n\nThe user has a cat named Luna.',
    );
    expect(
      find.byKey(const ValueKey('settings-personal-style-input')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('settings-personal-response-input')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('settings-personal-context-input')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('settings-personal-style-option-1')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('settings-personal-style-option-1')),
    );
    await tester.enterText(promptInput, 'Keep answers short and practical.');
    await tester.tap(
      find.byKey(const ValueKey('settings-personal-prompts-save')),
    );
    await tester.pumpAndSettle();

    expect(preferences.communicationStyle, 'Casual and friendly');
    expect(
      preferences.responsePreferences,
      'Keep answers short and practical.',
    );
    expect(preferences.personalContext, isEmpty);
    expect(
      profileStore.prompts['response_preferences'],
      'Keep answers short and practical.',
    );
    expect(profileStore.prompts['personal_context'], isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings Data page confirms and clears stored messages', (
    tester,
  ) async {
    final messageStore = _FakeChatMessageStore()
      ..messages.add(
        const ChatMessageRecord(
          id: 'existing',
          role: 'user',
          type: 'text',
          content: 'Stored message',
          timestamp: 'Senin, 1 Januari 2024, 10:00',
          createdAtUtc: 1,
        ),
      );
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScreen(
          appPreferences: _testPreferences(),
          onClearMessages: messageStore.deleteAllMessages,
          onReadMessages: messageStore.getMessages,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Data'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Stored message'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('settings-delete-all-messages')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Delete all messages?'), findsOneWidget);
    await tester.tap(find.text('Delete all'));
    await tester.pumpAndSettle();
    expect(messageStore.messages, isEmpty);
    expect(find.text('All messages deleted'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing Gemini key shows a setup panel that opens Configure', (
    tester,
  ) async {
    final apiKeyStore = _FakeGeminiApiKeyStore()..apiKey = null;
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: _FakeChatMessageStore(),
          apiKeyStore: apiKeyStore,
          geminiChatService: _FakeGeminiChatService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('chat-gemini-setup-banner')),
      findsOneWidget,
    );
    final emptyStateRect = tester.getRect(
      find.byKey(const ValueKey('chat-empty-state')),
    );
    final screenHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(emptyStateRect.top, lessThan(screenHeight / 2));
    await tester.tap(find.byTooltip('Notifications'));
    await tester.pumpAndSettle();
    final setupPanelRect = tester.getRect(
      find.byKey(const ValueKey('chat-gemini-setup-banner')),
    );
    final notificationPanelRect = tester.getRect(
      find.byKey(const ValueKey('chat-notifications-panel')),
    );
    expect(setupPanelRect.width, closeTo(notificationPanelRect.width, 0.1));
    expect(notificationPanelRect.top, greaterThan(setupPanelRect.bottom));
    await tester.tap(find.byKey(const ValueKey('chat-gemini-setup-button')));
    await tester.pumpAndSettle();
    expect(find.text('Configure'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings-gemini-api-card')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('room chat shows a skeleton while history loads', (tester) async {
    final loadCompleter = Completer<List<ChatMessageRecord>>();
    final messageStore = _FakeChatMessageStore()..loadCompleter = loadCompleter;
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: messageStore,
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: _FakeGeminiChatService(),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('chat-loading-skeleton')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-empty-state')), findsNothing);
    expect(find.byKey(const ValueKey('chat-message-list')), findsNothing);

    loadCompleter.complete(const []);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-loading-skeleton')), findsNothing);
    expect(find.byKey(const ValueKey('chat-empty-state')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loaded room chat jumps directly to the stable bottom', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final messageStore = _FakeChatMessageStore()
      ..messages.addAll(
        List.generate(
          36,
          (index) => ChatMessageRecord(
            id: 'history-$index',
            role: index.isEven ? 'user' : 'ai',
            type: 'text',
            content: List.filled(24, 'history message $index').join(' '),
            timestamp: 'Senin, 1 Januari 2024, 10:00',
            createdAtUtc: index + 1,
          ),
        ),
      );
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: messageStore,
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: _FakeGeminiChatService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey('chat-message-list')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(
      scrollable.position.pixels,
      closeTo(scrollable.position.maxScrollExtent, 0.1),
    );
    expect(find.byKey(const ValueKey('chat-scroll-to-bottom')), findsNothing);
    final settledOffset = scrollable.position.pixels;
    await tester.pump(const Duration(seconds: 2));
    expect(scrollable.position.pixels, settledOffset);
    expect(tester.takeException(), isNull);
  });

  testWidgets('stored voice notes render expired without persisted audio', (
    tester,
  ) async {
    final messageStore = _FakeChatMessageStore()
      ..messages.add(
        const ChatMessageRecord(
          id: 'expired-voice',
          role: 'user',
          type: 'voice_note',
          content: 'Transcribed words remain in history.',
          timestamp: 'Senin, 1 Januari 2024, 10:00',
          createdAtUtc: 1,
        ),
      );
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: messageStore,
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: _FakeGeminiChatService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('voice-note-expired-expired-voice')),
      findsOneWidget,
    );
    expect(find.byTooltip('Play voice message'), findsNothing);
    expect(find.text('Transcribed words remain in history.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('General appearance and language preferences are saved', (
    tester,
  ) async {
    final preferences = _testPreferences();
    await tester.pumpWidget(
      MaterialApp(home: SettingsScreen(appPreferences: preferences)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings-appearance-card')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark').last);
    await tester.pumpAndSettle();
    expect(preferences.themeMode, ThemeMode.dark);

    await tester.tap(find.byKey(const ValueKey('settings-language-card')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bahasa Indonesia'));
    await tester.pumpAndSettle();
    expect(find.text('Message font size'), findsNothing);
    expect(find.text('Ukuran teks pesan'), findsNothing);
    expect(find.byType(Slider), findsNothing);

    expect(preferences.language, AppLanguage.indonesian);
    final stored = await SharedPreferences.getInstance();
    expect(stored.getString('app.themeMode'), 'dark');
    expect(stored.getString('app.language'), 'indonesian');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'changing language and theme keeps chat localizations available',
    (tester) async {
      await _pumpCheyaApp(tester);
      await _enterPin(tester, '221208');
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('General'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('settings-appearance-card')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-language-card')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bahasa Indonesia'));
      await tester.pumpAndSettle();

      final composer = find.byKey(
        const ValueKey('composer-text-field'),
        skipOffstage: false,
      );
      expect(composer, findsOneWidget);
      expect(
        Localizations.localeOf(tester.element(composer)).languageCode,
        'id',
      );
      expect(MaterialLocalizations.of(tester.element(composer)), isNotNull);
      expect(Theme.of(tester.element(composer)).brightness, Brightness.dark);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('mobile settings expose no notification configuration', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: SettingsScreen(appPreferences: _testPreferences())),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();
    expect(find.text('NOTIFICATIONS'), findsNothing);
    expect(find.text('NOTIFICATION OPTIONS'), findsNothing);
    expect(find.text('Show notifications'), findsNothing);
    expect(find.text('App icon badge'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('room chat settings opens the Settings page', (tester) async {
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('General'), findsOneWidget);
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    expect(find.text('Personal profile'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('General'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Your chat room'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('composer toggles mic and visualize to send when typing', (
    tester,
  ) async {
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    expect(find.byKey(const ValueKey('composer-mic-button')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('composer-visualize-button')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('composer-send-button')), findsNothing);
    final plusButton = tester.widget<IconButton>(
      find.byKey(const ValueKey('composer-plus-button')),
    );
    expect(plusButton.style?.shape?.resolve({}), isA<CircleBorder>());
    expect(plusButton.style?.side?.resolve({})?.style, BorderStyle.none);
    final emptyFooter = tester.getRect(
      find.byKey(const ValueKey('chat-composer-capsule')),
    );
    expect(emptyFooter.height, 52);
    expect(
      tester
          .widget<Icon>(find.byKey(const ValueKey('composer-plus-icon')))
          .size,
      27,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('composer-mic-button')),
              matching: find.byType(Icon),
            ),
          )
          .size,
      24,
    );
    expect(
      tester
          .widget<Icon>(find.byKey(const ValueKey('composer-visualize-icon')))
          .size,
      23,
    );
    for (final controlKey in const [
      ValueKey('composer-plus-icon'),
      ValueKey('composer-mic-button'),
      ValueKey('composer-visualize-button'),
    ]) {
      expect(
        (tester.getCenter(find.byKey(controlKey)).dy - emptyFooter.center.dy)
            .abs(),
        lessThanOrEqualTo(2),
      );
    }
    expect(
      (tester.getCenter(find.text('Message...')).dy - emptyFooter.center.dy)
          .abs(),
      lessThanOrEqualTo(2),
    );

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('composer-mic-button')), findsNothing);
    expect(
      find.byKey(const ValueKey('composer-visualize-button')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('composer-send-button')), findsOneWidget);
    final sendFooter = tester.getRect(
      find.byKey(const ValueKey('chat-composer-capsule')),
    );
    expect(
      (tester.getCenter(find.byKey(const ValueKey('composer-send-icon'))).dy -
              sendFooter.center.dy)
          .abs(),
      lessThanOrEqualTo(2),
    );
    expect(
      tester
          .widget<Icon>(find.byKey(const ValueKey('composer-send-icon')))
          .size,
      24,
    );
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();
    expect(find.text('Hello'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('chat-message-markdown-0')),
      findsOneWidget,
    );
    final bubble = tester.widget<Container>(
      find
          .ancestor(of: find.text('Hello'), matching: find.byType(Container))
          .first,
    );
    final bubbleDecoration = bubble.decoration! as BoxDecoration;
    final bubbleBorderRadius = bubbleDecoration.borderRadius! as BorderRadius;
    expect(
      tester
          .getRect(
            find
                .ancestor(
                  of: find.text('Hello'),
                  matching: find.byType(Container),
                )
                .first,
          )
          .right,
      closeTo(
        tester.view.physicalSize.width / tester.view.devicePixelRatio - 8,
        1,
      ),
    );
    expect(
      bubble.constraints!.maxWidth,
      closeTo(
        (tester.view.physicalSize.width / tester.view.devicePixelRatio - 16) *
            0.86,
        0.1,
      ),
    );
    expect(bubbleDecoration.color, const Color(0xFF28292E));
    expect(
      bubble.padding,
      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    );
    expect(bubbleBorderRadius.bottomRight, const Radius.circular(4));
    expect(find.byKey(const ValueKey('composer-mic-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('composer-send-button')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark composer controls use the inverted contrast colors', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.dark,
        home: RoomChatScreen(onReportProblem: (_) {}),
      ),
    );

    expect(
      tester
          .widget<Icon>(find.byKey(const ValueKey('composer-plus-icon')))
          .color,
      Colors.white,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('composer-mic-button')),
              matching: find.byType(Icon),
            ),
          )
          .color,
      Colors.white,
    );

    final visualizeButton = tester.widget<IconButton>(
      find.byKey(const ValueKey('composer-visualize-button')),
    );
    final visualizeStyle = visualizeButton.style!;
    expect(visualizeStyle.backgroundColor?.resolve({}), Colors.white);
    expect(visualizeStyle.foregroundColor?.resolve({}), Colors.black);
    expect(
      visualizeStyle.side?.resolve({}),
      const BorderSide(color: Colors.white),
    );
    expect(
      tester
          .widget<Icon>(find.byKey(const ValueKey('composer-visualize-icon')))
          .color,
      Colors.black,
    );
    await tester.tap(find.byKey(const ValueKey('composer-plus-button')));
    await tester.pumpAndSettle();
    final menu = tester.widget<Material>(
      find.byKey(const ValueKey('attachment-menu')),
    );
    final menuColors = Theme.of(
      tester.element(find.byKey(const ValueKey('attachment-menu'))),
    ).colorScheme;
    expect(menuColors.brightness, Brightness.dark);
    expect(menu.color, menuColors.surface);
    final menuShape = menu.shape! as RoundedRectangleBorder;
    expect(menuShape.side.color, menuColors.outlineVariant);
    await tester.tap(find.byKey(const ValueKey('attachment-menu-dismiss')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Icon>(find.byKey(const ValueKey('composer-send-icon')))
          .color,
      Colors.white,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('report dialog uses theme colors and contrast border', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'app.themeMode': 'dark'});
    await tester.pumpWidget(
      CheyaApp(
        uriLauncher: (_) async => true,
        isBiometricsAvailable: () async => false,
        authenticateBiometrics: () async => false,
        appPreferences: _testPreferences(),
      ),
    );
    await tester.pumpAndSettle();
    await _enterPin(tester, '221208');
    await tester.tap(find.byTooltip('Report a problem'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('report-description-field')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('report-add-media-button')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<GridView>(
            find.descendant(
              of: find.byKey(const ValueKey('report-attachment-grid')),
              matching: find.byType(GridView),
            ),
          )
          .scrollDirection,
      Axis.horizontal,
    );
    final doneButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Done'),
    );
    expect(doneButton.style!.side!.resolve({})!.color, Colors.white);
    expect(tester.takeException(), isNull);
  });

  testWidgets('light report dialog uses a black Done border', (tester) async {
    SharedPreferences.setMockInitialValues({'app.themeMode': 'light'});
    await tester.pumpWidget(
      CheyaApp(
        uriLauncher: (_) async => true,
        isBiometricsAvailable: () async => false,
        authenticateBiometrics: () async => false,
        appPreferences: _testPreferences(),
      ),
    );
    await tester.pumpAndSettle();
    await _enterPin(tester, '221208');
    await tester.tap(find.byTooltip('Report a problem'));
    await tester.pumpAndSettle();

    final doneButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Done'),
    );
    expect(doneButton.style!.side!.resolve({})!.color, Colors.black);
    expect(tester.takeException(), isNull);
  });

  testWidgets('multiline composer caps at four lines and anchors controls', (
    tester,
  ) async {
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    await tester.enterText(
      find.byType(TextField),
      'one\ntwo\nthree\nfour\nfive\nsix\nseven',
    );
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    final plus = tester.getRect(
      find.byKey(const ValueKey('composer-plus-icon')),
    );
    final footer = tester.getRect(
      find.byKey(const ValueKey('chat-composer-capsule')),
    );
    final textFieldRect = tester.getRect(
      find.byKey(const ValueKey('composer-text-field')),
    );
    expect(field.maxLines, 4);
    expect(footer.left, lessThanOrEqualTo(8));
    expect(textFieldRect.width, greaterThan(500));
    final sendIcon = tester.getRect(
      find.byKey(const ValueKey('composer-send-icon')),
    );
    expect((plus.center.dy - sendIcon.center.dy).abs(), lessThanOrEqualTo(2));
    expect(footer.bottom - sendIcon.center.dy, inInclusiveRange(20, 32));
    expect(footer.height, lessThan(180));
    expect(tester.takeException(), isNull);
  });

  testWidgets('successful message sends play the notification sound once', (
    tester,
  ) async {
    var sendSoundCount = 0;
    var receiveSoundCount = 0;
    final messageStore = _FakeChatMessageStore();
    final gemini = _FakeGeminiChatService();
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          onSendSound: () async => sendSoundCount++,
          onReceiveSound: () async => receiveSoundCount++,
          chatMessageStore: messageStore,
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
        ),
      ),
    );

    expect(sendSoundCount, 0);
    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    expect(sendSoundCount, 1);
    expect(receiveSoundCount, 1);
    expect(gemini.requestCount, 1);
    expect(messageStore.messages.map((message) => message.role), [
      'user',
      'model',
    ]);
    expect(find.text('Hello'), findsOneWidget);
    expect(find.text('AI reply'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI reply is unboxed and uses the available chat width', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final longReply = List.filled(90, 'Long AI response segment').join(' ');
    final gemini = _FakeGeminiChatService()..streamedChunks = [longReply];
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: _FakeChatMessageStore(),
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    final aiMessage = find.byKey(const ValueKey('chat-message-bubble-1'));
    expect(aiMessage, findsOneWidget);
    expect(tester.widget<SizedBox>(aiMessage).width, closeTo(377, 1));
    expect(find.textContaining('Long AI response segment'), findsWidgets);
    expect(find.byKey(const ValueKey('chat-message-see-more-1')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Vent and Unwind toggle in the composer without changing chat', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));
    await tester.pumpAndSettle();

    final modeButton = find.byKey(
      const ValueKey('composer-vent-unwind-button'),
    );
    expect(find.text('Vent'), findsOneWidget);
    expect(find.byIcon(LucideIcons.volumeX), findsOneWidget);
    expect(
      tester.getRect(modeButton).right,
      lessThan(
        tester.getRect(find.byKey(const ValueKey('composer-mic-button'))).left,
      ),
    );
    final buttonStyle = tester.widget<OutlinedButton>(modeButton).style!;
    expect(buttonStyle.side!.resolve({})!.style, BorderStyle.solid);

    await tester.tap(modeButton);
    await tester.pump();
    expect(find.text('Unwind'), findsOneWidget);
    expect(find.byIcon(LucideIcons.volume2), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('composer-text-field')),
      'Keep this as a visual mode',
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('composer-mic-button')), findsNothing);
    final sendButton = find.byKey(const ValueKey('composer-send-button'));
    expect(sendButton, findsOneWidget);
    expect(
      tester.getRect(modeButton).right,
      lessThan(tester.getRect(sendButton).left),
    );
    expect(find.text('Keep this as a visual mode'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI replies show inactive action buttons below the response', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final messageStore = _FakeChatMessageStore();
    final gemini = _FakeGeminiChatService()..streamedChunks = ['A short reply'];
    var reportCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) => reportCount++,
          chatMessageStore: messageStore,
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    for (final action in [
      'like',
      'dislike',
      'copy',
      'report',
      'speech',
      'regenerate',
    ]) {
      expect(find.byKey(ValueKey('chat-ai-$action-1')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('chat-ai-warning-1')), findsNothing);
    final likeButton = tester.widget<IconButton>(
      find.byKey(const ValueKey('chat-ai-like-1')),
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('chat-ai-like-1')),
              matching: find.byType(Icon),
            ),
          )
          .size,
      18,
    );
    final actionRects = [
      for (final action in [
        'like',
        'dislike',
        'copy',
        'report',
        'speech',
        'regenerate',
      ])
        tester.getRect(find.byKey(ValueKey('chat-ai-$action-1'))),
    ];
    for (final rect in actionRects) {
      expect(rect.size, const Size(32, 36));
    }
    for (var index = 1; index < 5; index++) {
      expect(
        actionRects[index].left - actionRects[index - 1].right,
        closeTo(4, 0.1),
      );
    }
    final aiTextRect = tester.getRect(find.text('A short reply'));
    final likeRect = tester.getRect(
      find.byKey(const ValueKey('chat-ai-like-1')),
    );
    final likeIconRect = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('chat-ai-like-1')),
        matching: find.byType(Icon),
      ),
    );
    expect(likeRect.left, closeTo(aiTextRect.left, 0.1));
    expect(likeIconRect.center.dx, closeTo(likeRect.center.dx, 0.1));
    expect(likeIconRect.center.dy, closeTo(likeRect.center.dy, 0.1));
    final userBubbleRect = tester.getRect(
      find.byKey(const ValueKey('chat-message-bubble-0')),
    );
    final aiMessageRect = tester.getRect(
      find.byKey(const ValueKey('chat-message-bubble-1')),
    );
    final actionsRect = tester.getRect(
      find.byKey(const ValueKey('chat-ai-actions-1')),
    );
    expect(actionsRect.left, closeTo(aiMessageRect.left, 0.1));
    expect(actionsRect.right, closeTo(aiMessageRect.right, 0.1));
    expect(actionsRect.right, closeTo(userBubbleRect.right, 0.1));
    final regenerateRect = actionRects.last;
    final regenerateIconRect = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('chat-ai-regenerate-1')),
        matching: find.byType(Icon),
      ),
    );
    expect(regenerateRect.right, closeTo(userBubbleRect.right, 0.1));
    expect(regenerateRect.left - actionRects[4].right, greaterThan(80));
    expect(
      regenerateIconRect.center.dx,
      closeTo(regenerateRect.center.dx, 0.1),
    );
    expect(
      regenerateIconRect.center.dy,
      closeTo(regenerateRect.center.dy, 0.1),
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byWidget(likeButton),
              matching: find.byType(Icon),
            ),
          )
          .color,
      Colors.grey.shade600,
    );
    await tester.tap(find.byKey(const ValueKey('chat-ai-like-1')));
    await tester.tap(find.byKey(const ValueKey('chat-ai-report-1')));
    expect(reportCount, 1);
    await tester.tap(find.byKey(const ValueKey('chat-ai-regenerate-1')));
    await tester.pump();

    expect(messageStore.messages.map((message) => message.role), [
      'user',
      'model',
    ]);
    expect(find.text('A short reply'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI copy action copies rendered text without Markdown syntax', (
    tester,
  ) async {
    final clipboardCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') clipboardCalls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final gemini = _FakeGeminiChatService()
      ..streamedChunks = [
        '# Heading\n\n**Bold** and _italic_; [site](https://example.com)\n\n- item',
      ];
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: _FakeChatMessageStore(),
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-ai-copy-1')));
    await tester.pumpAndSettle();

    expect(clipboardCalls, hasLength(1));
    expect(clipboardCalls.single.arguments, {
      'text': 'Heading\nBold and italic; site\n• item',
    });
    expect(find.text('Message copied'), findsOneWidget);
    final copyButton = find.byKey(const ValueKey('chat-ai-copy-1'));
    expect(tester.widget<IconButton>(copyButton).tooltip, 'Copied');
    expect(
      find.descendant(
        of: copyButton,
        matching: find.byIcon(Icons.check_rounded),
      ),
      findsOneWidget,
    );

    await tester.pump(const Duration(milliseconds: 1500));
    expect(
      find.descendant(
        of: copyButton,
        matching: find.byIcon(Icons.content_copy_rounded),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('short app toasts size to their text', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppToast(context, 'Copied'),
              child: const Text('Show toast'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show toast'));
    await tester.pumpAndSettle();
    final shortToastWidth = tester
        .getSize(
          find
              .descendant(
                of: find.byKey(const ValueKey('app-toast')),
                matching: find.byType(Material),
              )
              .first,
        )
        .width;
    expect(shortToastWidth, lessThan(180));
    expect(tester.takeException(), isNull);
  });

  testWidgets('long app toasts stay within their maximum width', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const message =
        'This is a longer notification with enough detail to wrap onto more than one line.';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppToast(context, message),
              child: const Text('Show toast'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show toast'));
    await tester.pumpAndSettle();
    final toast = find.byKey(const ValueKey('app-toast'));
    final toastWidth = tester
        .getSize(
          find.descendant(of: toast, matching: find.byType(Material)).first,
        )
        .width;
    expect(toastWidth, greaterThan(180));
    expect(toastWidth, lessThanOrEqualTo(360));
    final toastText = tester.widget<Text>(
      find.descendant(of: toast, matching: find.byType(Text)),
    );
    expect(toastText.data, message.substring(0, message.length - 1));
    expect(toastText.maxLines, 1);
    expect(toastText.softWrap, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI chunks render during the stream and persist incrementally', (
    tester,
  ) async {
    final firstChunkSent = Completer<void>();
    final finishStream = Completer<void>();
    var sendSoundCount = 0;
    var receiveSoundCount = 0;
    final messageStore = _FakeChatMessageStore();
    final gemini = _FakeGeminiChatService()
      ..streamedChunks = ['The reply ', 'continues']
      ..onStreamChunk = (chunk) async {
        if (chunk == 'The reply ') {
          firstChunkSent.complete();
          await finishStream.future;
        }
      };
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          onSendSound: () async => sendSoundCount++,
          onReceiveSound: () async => receiveSoundCount++,
          chatMessageStore: messageStore,
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Stream this');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pump();
    await firstChunkSent.future;
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.textContaining('The'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('composer-ai-response-spinner')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('composer-mic-button')))
          .onPressed,
      isNull,
    );
    expect(sendSoundCount, 1);
    expect(receiveSoundCount, 1);
    expect(
      messageStore.messages
          .singleWhere((record) => record.role == 'model')
          .content,
      'The reply ',
    );

    finishStream.complete();
    await tester.pumpAndSettle();
    expect(
      messageStore.messages
          .singleWhere((record) => record.role == 'model')
          .content,
      'The reply continues',
    );
    expect(find.textContaining('continues'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('composer-ai-response-spinner')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved profile name is passed to the AI request', (tester) async {
    final profileStore = _MemoryProfileNameStore()..name = 'Cheya';
    final preferences = _testPreferences(profileStore);
    await preferences.load();
    final gemini = _FakeGeminiChatService();
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          appPreferences: preferences,
          chatMessageStore: _FakeChatMessageStore(),
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    expect(gemini.requestUserNames, ['Cheya']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved AI prompt preferences are passed with relevant context', (
    tester,
  ) async {
    final preferences = _testPreferences()
      ..communicationStyle = 'Warm and casual'
      ..responsePreferences = 'Keep answers brief'
      ..personalContext = 'The user has a cat named Luna.';
    final gemini = _FakeGeminiChatService();
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          appPreferences: preferences,
          chatMessageStore: _FakeChatMessageStore(),
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Tell me about cats');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    expect(gemini.requestCommunicationStyles, ['Warm and casual']);
    expect(gemini.requestResponsePreferences, ['Keep answers brief']);
    expect(gemini.requestPersonalContexts, ['The user has a cat named Luna.']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('generated AI timestamps are removed before saving', (
    tester,
  ) async {
    final messageStore = _FakeChatMessageStore();
    final gemini = _FakeGeminiChatService()
      ..streamedChunks = [
        '[Internal message timestamp: Sunday, 1 November 2026, 18:03]\nActual AI reply',
      ];
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: messageStore,
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    final aiMessage = messageStore.messages.singleWhere(
      (record) => record.role == 'model',
    );
    expect(aiMessage.content, 'Actual AI reply');
    expect(find.textContaining('Sunday, 1 November 2026, 18:03'), findsNothing);
    expect(find.textContaining('Actual AI reply'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI timestamp text is hidden in chat but remains stored', (
    tester,
  ) async {
    const timestamp = 'Minggu, 1 November 2026, 18:03';
    final messageStore = _FakeChatMessageStore()
      ..messages.add(
        const ChatMessageRecord(
          id: 'ai-with-leading-timestamp',
          role: 'ai',
          type: 'text',
          content:
              '$timestamp\nActual AI reply\nTimestamp: 2026-11-01T18:03:00Z',
          timestamp: 'Minggu, 1 November 2026, 18:03',
          createdAtUtc: 1,
        ),
      );
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: messageStore,
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: _FakeGeminiChatService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Actual AI reply'), findsOneWidget);
    expect(find.text(timestamp), findsNothing);
    expect(find.textContaining('2026-11-01T18:03:00Z'), findsNothing);
    expect(messageStore.messages.single.content, contains(timestamp));
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI URLs render title, image, and description previews', (
    tester,
  ) async {
    final gemini = _FakeGeminiChatService()
      ..streamedChunks = ['Read this: https://example.com/article'];
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: _FakeChatMessageStore(),
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
          linkPreviewLoader: (uri) async {
            expect(uri.host, 'example.com');
            return const ChatLinkPreview(
              title: 'Preview title',
              description: 'A helpful preview description.',
              imageUrl: 'https://example.com/preview.jpg',
            );
          },
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Give me a link');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('chat-link-preview-example.com')),
      findsOneWidget,
    );
    expect(find.text('Preview title'), findsOneWidget);
    expect(find.text('A helpful preview description.'), findsOneWidget);
    expect(find.byType(Image), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed Gemini keys are skipped on later messages', (
    tester,
  ) async {
    final messageStore = _FakeChatMessageStore();
    final apiKeyStore = _FakeGeminiApiKeyStore()
      ..apiKeys = ['cached-failure', 'backup-key'];
    final gemini = _FakeGeminiChatService()
      ..failuresByApiKey['cached-failure'] = StateError('rate limited');
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: messageStore,
          apiKeyStore: apiKeyStore,
          geminiChatService: gemini,
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'First request');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Second request');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    expect(gemini.attemptedApiKeys, [
      'cached-failure',
      'backup-key',
      'backup-key',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('database failure keeps the message in cache and skips Gemini', (
    tester,
  ) async {
    var playCount = 0;
    final messageStore = _FakeChatMessageStore()
      ..insertFailure = StateError('database unavailable');
    final gemini = _FakeGeminiChatService();
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          onSendSound: () async => playCount++,
          chatMessageStore: messageStore,
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: gemini,
        ),
      ),
    );

    final longMessage = List.filled(30, 'Keep this in cache').join(' ');
    await tester.enterText(find.byType(TextField), longMessage);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Keep this in cache'), findsOneWidget);
    expect(find.byTooltip('Retry message'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('chat-notifications-unread-count')),
      findsOneWidget,
    );
    final retryIconRect = tester.getRect(
      find.descendant(
        of: find.byTooltip('Retry message'),
        matching: find.byType(Icon),
      ),
    );
    final retryButtonRect = tester.getRect(
      find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Retry message',
      ),
    );
    final bubbleRect = tester.getRect(
      find.byKey(const ValueKey('chat-message-bubble-0')),
    );
    expect(retryIconRect.bottom, closeTo(bubbleRect.bottom, 1));
    expect(retryButtonRect.size, const Size(32, 36));
    expect(retryButtonRect.right, closeTo(bubbleRect.left, 0.1));
    expect(retryIconRect.right, closeTo(bubbleRect.left - 7, 1));
    expect(messageStore.messages, isEmpty);
    expect(gemini.requestCount, 0);
    expect(playCount, 0);
    await tester.tap(find.byTooltip('Notifications'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Could not save your message locally'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('chat-notifications-unread-count')),
      findsNothing,
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('chat-notifications-panel')))
          .height,
      lessThan(100),
    );
    final notificationPanelRect = tester.getRect(
      find.byKey(const ValueKey('chat-notifications-panel')),
    );
    final notificationIconRect = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('chat-notifications-panel')),
        matching: find.byIcon(CupertinoIcons.bell),
      ),
    );
    expect(notificationIconRect.top - notificationPanelRect.top, lessThan(20));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Gemini failure removes the saved row and retry resends it', (
    tester,
  ) async {
    final messageStore = _FakeChatMessageStore();
    final apiKeyStore = _FakeGeminiApiKeyStore();
    final gemini = _FakeGeminiChatService()
      ..requestFailure = StateError('offline');
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          chatMessageStore: messageStore,
          apiKeyStore: apiKeyStore,
          geminiChatService: gemini,
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Retry with Gemini');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();
    expect(messageStore.messages, isEmpty);
    expect(gemini.requestCount, 1);
    expect(find.byTooltip('Retry message'), findsOneWidget);

    gemini.requestFailure = null;
    apiKeyStore.apiKeys.add('retry-api-key');
    await tester.tap(find.byTooltip('Retry message'));
    await tester.pumpAndSettle();
    expect(gemini.requestCount, 2);
    expect(messageStore.messages.map((message) => message.role), [
      'user',
      'model',
    ]);
    expect(find.text('AI reply'), findsOneWidget);
    expect(find.byTooltip('Retry message'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'failed exchange save retries persistence without another AI call',
    (tester) async {
      final messageStore = _FakeChatMessageStore()
        ..saveFailure = StateError('disk full');
      final gemini = _FakeGeminiChatService();
      await tester.pumpWidget(
        MaterialApp(
          home: RoomChatScreen(
            onReportProblem: (_) {},
            chatMessageStore: messageStore,
            apiKeyStore: _FakeGeminiApiKeyStore(),
            geminiChatService: gemini,
          ),
        ),
      );

      await tester.enterText(find.byType(TextField), 'Keep cached reply');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
      expect(gemini.requestCount, 1);
      expect(messageStore.messages, isEmpty);
      expect(find.text('AI reply'), findsOneWidget);
      expect(find.byTooltip('Retry message'), findsOneWidget);

      messageStore.saveFailure = null;
      await tester.tap(find.byTooltip('Retry message'));
      await tester.pumpAndSettle();
      expect(gemini.requestCount, 1);
      expect(messageStore.messages.map((message) => message.role), [
        'user',
        'model',
      ]);
      expect(find.byTooltip('Retry message'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'footer backdrop starts at capsule center and header gets bounded blur',
    (tester) async {
      for (final theme in [ThemeData.light(), ThemeData.dark()]) {
        await tester.pumpWidget(
          MaterialApp(theme: theme, home: _testRoomChatWithFakeServices()),
        );
        await tester.pumpAndSettle();

        expect(
          tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          Colors.transparent,
        );
        for (final key in const [
          ValueKey('chat-header-capsule'),
          ValueKey('chat-header-actions-capsule'),
          ValueKey('chat-composer-capsule'),
        ]) {
          final decoration =
              tester.widget<Container>(find.byKey(key)).decoration!
                  as BoxDecoration;
          expect(decoration.color, theme.colorScheme.surface);
          expect(decoration.border, isNotNull);
        }
        final composerDecoration = tester
            .widget<TextField>(find.byType(TextField))
            .decoration!;
        expect(composerDecoration.filled, isFalse);
        expect(composerDecoration.border, InputBorder.none);

        final footerBackdrop = tester.widget<ColoredBox>(
          find.byKey(const ValueKey('chat-footer-backdrop')),
        );
        expect(footerBackdrop.color, theme.colorScheme.surface);
        final backdropRect = tester.getRect(
          find.byKey(const ValueKey('chat-footer-backdrop')),
        );
        final capsuleRect = tester.getRect(
          find.byKey(const ValueKey('chat-composer-capsule')),
        );
        expect(backdropRect.top, closeTo(capsuleRect.center.dy, 2));
        expect(backdropRect.width, tester.getSize(find.byType(Scaffold)).width);
        final headerBlurRect = tester.getRect(
          find.byKey(const ValueKey('chat-header-backdrop-blur')),
        );
        final headerActionsRect = tester.getRect(
          find.byKey(const ValueKey('chat-header-actions-capsule')),
        );
        final headerBlurRegionRect = tester.getRect(
          find.byKey(const ValueKey('chat-header-blur-region')),
        );
        expect(headerBlurRegionRect.bottom, lessThan(headerActionsRect.bottom));
        expect(
          headerBlurRegionRect.bottom,
          closeTo(headerActionsRect.bottom - 8, 1),
        );
        expect(headerBlurRect.bottom, lessThan(headerActionsRect.center.dy));
        final headerBlur = tester.widget<BackdropFilter>(
          find.byKey(const ValueKey('chat-header-backdrop-blur')),
        );
        expect(headerBlur.filter, ImageFilter.blur(sigmaX: 10, sigmaY: 10));
        final lastFadeLayer = tester.widget<BackdropFilter>(
          find.byKey(const ValueKey('chat-header-blur-fade-7')),
        );
        expect(lastFadeLayer.filter, ImageFilter.blur(sigmaX: 0, sigmaY: 0));
        final blurLayer = tester.widget<ColoredBox>(
          find.descendant(
            of: find.byKey(const ValueKey('chat-header-backdrop-blur')),
            matching: find.byType(ColoredBox),
          ),
        );
        expect(blurLayer.color.a, closeTo(0.01, 0.001));

        final bodyBackground = tester.widget<ColoredBox>(
          find.byKey(const ValueKey('chat-body-background')),
        );
        expect(bodyBackground.color, theme.colorScheme.surfaceContainerLowest);
        expect(
          tester.getRect(find.byKey(const ValueKey('chat-body-background'))),
          tester.getRect(find.byType(Scaffold)),
        );

        await tester.enterText(find.byType(TextField), 'Body behind capsules');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('composer-send-button')));
        await tester.pumpAndSettle();
        expect(
          tester.getRect(find.byKey(const ValueKey('chat-message-list'))),
          tester.getRect(find.byKey(const ValueKey('chat-body-background'))),
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('chat renders Markdown code blocks and expands long messages', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    await tester.enterText(
      find.byType(TextField),
      '**bold** _italic_ `inline`\n\n```dart\nprint("hello");\n```',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('bold'), findsOneWidget);
    expect(find.textContaining('italic'), findsOneWidget);
    expect(find.textContaining('inline'), findsOneWidget);
    expect(find.text('dart'), findsOneWidget);
    expect(find.text('print("hello");'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-code-copy-button')), findsOneWidget);
    expect(
      tester
          .getSize(find.byKey(const ValueKey('chat-code-block-header')))
          .height,
      25,
    );
    expect(
      find.byKey(const ValueKey('chat-code-line-numbers')),
      findsOneWidget,
    );
    final codeHeaderRect = tester.getRect(
      find.byKey(const ValueKey('chat-code-block-header')),
    );
    final lineNumbersRect = tester.getRect(
      find.byKey(const ValueKey('chat-code-line-numbers')),
    );
    final copyButtonRect = tester.getRect(
      find.byKey(const ValueKey('chat-code-copy-button')),
    );
    expect(lineNumbersRect.left, closeTo(codeHeaderRect.left + 4, 0.1));
    expect(copyButtonRect.right, closeTo(codeHeaderRect.right, 0.1));
    final clipboardCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') clipboardCalls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('chat-code-copy-button')));
    await tester.pumpAndSettle();
    expect(clipboardCalls, hasLength(1));
    expect(clipboardCalls.single.arguments, {'text': 'print("hello");'});
    expect(find.text('Code copied'), findsOneWidget);
    final toastRect = tester.getRect(
      find
          .descendant(
            of: find.byKey(const ValueKey('app-toast')),
            matching: find.byType(Material),
          )
          .first,
    );
    final messengerRect = tester.getRect(find.byType(ScaffoldMessenger));
    expect(toastRect.width, greaterThan(110));
    expect(toastRect.width, lessThan(180));
    expect(toastRect.left, greaterThanOrEqualTo(messengerRect.left));
    expect(toastRect.right, lessThanOrEqualTo(messengerRect.right + 20));
    expect(toastRect.center.dx, closeTo(messengerRect.center.dx, 20));
    expect(find.byIcon(LucideIcons.check), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          key: const ValueKey('isolated-see-more-chat'),
          onReportProblem: (_) {},
          chatMessageStore: _FakeChatMessageStore(),
          apiKeyStore: _FakeGeminiApiKeyStore(),
          geminiChatService: _FakeGeminiChatService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final longMessage = List.generate(120, (index) => 'word$index').join(' ');
    await tester.enterText(find.byType(TextField), longMessage);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    final seeMore = find.byKey(const ValueKey('chat-message-see-more-0'));
    expect(seeMore, findsOneWidget);
    final preview = tester.widget<Text>(seeMore);
    expect(preview.data, 'See more...');
    expect(preview.style?.color, Colors.white);
    expect(preview.style?.fontWeight, FontWeight.bold);
    await tester.tap(seeMore);
    await tester.pumpAndSettle();
    expect(seeMore, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('plus menu offers Camera, Photo, and File', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    await tester.tap(find.byTooltip('Add attachment'));
    await tester.pumpAndSettle();

    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Photo'), findsOneWidget);
    expect(find.text('File'), findsOneWidget);
    final menu = tester.getSize(find.byKey(const ValueKey('attachment-menu')));
    expect(menu.height, greaterThan(menu.width / 2));
    expect(menu.height, greaterThan(150));
    final menuFinder = find.byKey(const ValueKey('attachment-menu'));
    final menuColors = Theme.of(tester.element(menuFinder)).colorScheme;
    expect(tester.widget<Material>(menuFinder).color, menuColors.surface);
    expect(find.byType(VerticalDivider), findsNothing);
    await tester.tap(find.byKey(const ValueKey('attachment-choice-photo')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Gallery'), findsNothing);
    expect(find.byKey(const ValueKey('gallery-close-button')), findsNothing);
    expect(find.byKey(const ValueKey('attachment-menu')), findsNothing);
    final handle = find.byKey(const ValueKey('gallery-drag-handle'));
    expect(handle, findsOneWidget);
    final sheet = find.byKey(const ValueKey('gallery-sheet'));
    final initialHeight = tester.getSize(sheet).height;
    expect(initialHeight, closeTo(852 * 0.66, 4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('long unbroken messages keep See more visible on the preview', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    final longMessage = '0123456789abcde_' * 80;
    await tester.enterText(find.byType(TextField), longMessage);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    final seeMore = find.byKey(const ValueKey('chat-message-see-more-0'));
    expect(seeMore, findsOneWidget);
    final preview = tester.widget<Text>(seeMore);
    expect(preview.data, 'See more...');
    expect(longMessage.length, greaterThan(0));
    await tester.tap(seeMore);
    await tester.pumpAndSettle();
    expect(seeMore, findsNothing);
    expect(
      find.byKey(const ValueKey('chat-message-markdown-0')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('slow downward gallery drag closes only the photo sheet', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showMediaGallery(context),
              child: const Text('Open gallery'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open gallery'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final handle = find.byKey(const ValueKey('gallery-drag-handle'));
    final start = tester.getCenter(handle);
    expect(start.dy, lessThan(852));
    final gesture = await tester.startGesture(start);
    for (var index = 0; index < 20; index++) {
      await gesture.moveBy(const Offset(0, 15));
      await tester.pump(const Duration(milliseconds: 30));
    }
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byKey(const ValueKey('gallery-sheet')), findsNothing);
    expect(find.text('Open gallery'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('gallery handle stays pinned while resizing and closes sheet', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showMediaGallery(context),
              child: const Text('Open gallery'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open gallery'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final sheet = find.byKey(const ValueKey('gallery-sheet'));
    final handle = find.byKey(const ValueKey('gallery-drag-handle'));
    final initialHeight = tester.getSize(sheet).height;
    await tester.drag(handle, const Offset(0, -160));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.getSize(sheet).height, greaterThan(initialHeight));
    expect(handle, findsOneWidget);
    expect(tester.getRect(handle).top, closeTo(tester.getRect(sheet).top, 1));

    await tester.drag(handle, const Offset(0, 600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(sheet, findsNothing);
    expect(find.text('Open gallery'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('media preview fills the app without an app bar', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: MediaPreviewScreen(media: [])),
    );

    expect(find.byKey(const ValueKey('media-preview-screen')), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byKey(const ValueKey('media-preview-close')), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const ValueKey('media-preview-close'))).top,
      lessThan(100),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('media preview zooms, pans, and resets after touch release', (
    tester,
  ) async {
    final media = PickedMedia.fromFile(
      File('/tmp/cheya-preview-gesture-test.png'),
      mimeType: 'image/png',
    );
    await tester.pumpWidget(
      MaterialApp(home: MediaPreviewScreen(media: [media])),
    );
    await tester.pumpAndSettle();

    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    final transformation = viewer.transformationController!;
    final firstFinger = await tester.startGesture(const Offset(250, 300));
    final secondFinger = await tester.startGesture(
      const Offset(450, 300),
      pointer: 2,
    );
    await secondFinger.moveTo(const Offset(550, 300));
    await tester.pump();
    expect(transformation.value.getMaxScaleOnAxis(), greaterThan(1));

    await secondFinger.up();
    await tester.pump();
    await firstFinger.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(transformation.value.getTranslation().x, isNot(0));

    await firstFinger.up();
    await tester.pump();
    expect(transformation.value, Matrix4.identity());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ZArchiver selections display as file attachments without preview',
    (tester) async {
      const filePath = '/tmp/cheya-test-attachment-report.pdf';
      const channel = MethodChannel('com.neverlabs.cheya/file_picker');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'pickFiles');
        return [
          {
            'path': filePath,
            'name': 'report.pdf',
            'mimeType': 'application/pdf',
          },
          {
            'path': '/tmp/cheya-test-attachment-clip.mp4',
            'name': 'clip.mp4',
            'mimeType': 'video/mp4',
          },
        ];
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
      });

      await tester.pumpWidget(
        MaterialApp(home: _testRoomChatWithFakeServices()),
      );
      await tester.tap(find.byTooltip('Add attachment'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('attachment-choice-file')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const ValueKey('composer-selected-media')),
        findsOneWidget,
      );
      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.text('clip.mp4'), findsOneWidget);
      expect(find.byKey(const ValueKey('media-preview-screen')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('composer-preview-media-0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('composer-preview-media-1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('media-preview-screen')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('camera screen only exposes photo capture controls', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: CameraCaptureScreen()));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('camera-capture-screen')), findsOneWidget);
    expect(find.byKey(const ValueKey('camera-shutter-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('camera-switch-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('camera-flash-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('camera-close-button')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('composer input sits above controls while the keyboard is open', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(() {
      tester.view.resetViewInsets();
      tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));
    await tester.pumpAndSettle();

    final field = tester.getRect(
      find.byKey(const ValueKey('composer-text-field')),
    );
    final controls = tester.getRect(
      find.byKey(const ValueKey('composer-plus-button')),
    );
    final footer = tester.getRect(
      find.byKey(const ValueKey('chat-composer-capsule')),
    );
    expect(field.bottom, lessThan(controls.top + 10));
    expect(footer.height, greaterThan(80));
    expect(
      (tester.getCenter(find.text('Message...')).dy - field.center.dy).abs(),
      lessThanOrEqualTo(2),
    );
    final inputDecoration = tester
        .widget<TextField>(find.byKey(const ValueKey('composer-text-field')))
        .decoration!;
    expect(inputDecoration.filled, isFalse);
    expect(inputDecoration.border, InputBorder.none);
    for (final controlKey in const [
      ValueKey('composer-plus-button'),
      ValueKey('composer-mic-button'),
      ValueKey('composer-visualize-button'),
    ]) {
      expect(
        (tester.getCenter(find.byKey(controlKey)).dy - controls.center.dy)
            .abs(),
        lessThanOrEqualTo(2),
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('composer retains focus as the keyboard opens', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    final fieldFinder = find.byKey(const ValueKey('composer-text-field'));
    await tester.tap(fieldFinder);
    await tester.pump();

    final focusNode = tester.widget<TextField>(fieldFinder).focusNode!;
    expect(focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    expect(focusNode.hasFocus, isTrue);
    expect(tester.view.viewInsets.bottom, 300);

    tester.testTextInput.hide();
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(24, 300));
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);

    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await tester.tap(fieldFinder);
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('chat keeps messages chronological and newest at the bottom', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    final listFinder = find.byKey(const ValueKey('chat-message-list'));
    await tester.enterText(find.byType(TextField), 'Older message');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Newest message');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    expect(tester.widget<ListView>(listFinder).reverse, isFalse);
    expect(
      tester.widget<ListView>(listFinder).physics,
      isA<BouncingScrollPhysics>(),
    );
    final olderMessage = tester.getRect(
      find.byKey(const ValueKey('chat-message-bubble-0')),
    );
    final newestMessage = tester.getRect(
      find.byKey(const ValueKey('chat-message-bubble-1')),
    );
    expect(newestMessage.center.dy, greaterThan(olderMessage.center.dy));
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: listFinder, matching: find.byType(Scrollable)),
    );
    expect(
      scrollable.position.pixels,
      closeTo(scrollable.position.maxScrollExtent, 0.1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('user bubbles stay right-aligned with a narrower max width', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    final longMessage = List.filled(30, 'wide message').join(' ');
    await tester.enterText(find.byType(TextField), longMessage);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();

    final bubble = tester.getRect(
      find.byKey(const ValueKey('chat-message-bubble-0')),
    );
    expect(bubble.right, closeTo(385, 1));
    expect(bubble.left, closeTo(60, 2));
    expect(bubble.width, closeTo(325, 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'scroll-to-bottom button appears up-thread and returns to latest',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(home: _testRoomChatWithFakeServices()),
      );

      final longMessage = List.generate(
        35,
        (index) => 'message$index',
      ).join(' ');
      for (var index = 0; index < 8; index++) {
        await tester.enterText(find.byType(TextField), '$index $longMessage');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('composer-send-button')));
        await tester.pumpAndSettle();
      }

      final button = find.byKey(const ValueKey('chat-scroll-to-bottom'));
      expect(button, findsNothing);

      final listFinder = find.byKey(const ValueKey('chat-message-list'));
      await tester.drag(listFinder, const Offset(0, 320));
      await tester.pumpAndSettle();
      expect(button, findsOneWidget);
      final buttonRect = tester.getRect(button);
      final footerRect = tester.getRect(
        find.byKey(const ValueKey('chat-composer-capsule')),
      );
      final visualizeRect = tester.getRect(
        find.byKey(const ValueKey('composer-visualize-button')),
      );
      expect(buttonRect.bottom, lessThan(footerRect.top));
      expect(footerRect.top - buttonRect.bottom, lessThan(10));
      expect(buttonRect.center.dy, lessThan(visualizeRect.center.dy));
      expect(buttonRect.center.dx, closeTo(visualizeRect.center.dx, 1));

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      final keyboardButtonRect = tester.getRect(button);
      final keyboardFooterRect = tester.getRect(
        find.byKey(const ValueKey('chat-composer-capsule')),
      );
      expect(keyboardButtonRect.bottom, lessThan(keyboardFooterRect.top));

      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: listFinder, matching: find.byType(Scrollable)),
      );
      expect(
        scrollable.position.pixels,
        closeTo(scrollable.position.maxScrollExtent, 0.1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('opening keyboard while scrolled up preserves chat position', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() {
      tester.view.resetViewInsets();
      tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    final longMessage = List.generate(35, (index) => 'message$index').join(' ');
    for (var index = 0; index < 8; index++) {
      await tester.enterText(find.byType(TextField), '$index $longMessage');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
    }

    final listFinder = find.byKey(const ValueKey('chat-message-list'));
    await tester.drag(listFinder, const Offset(0, 320));
    await tester.pumpAndSettle();
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: listFinder, matching: find.byType(Scrollable)),
    );
    final positionBeforeKeyboard = scrollable.position.pixels;
    expect(
      positionBeforeKeyboard,
      lessThan(scrollable.position.maxScrollExtent),
    );

    await tester.tap(find.byKey(const ValueKey('composer-text-field')));
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    expect(scrollable.position.pixels, closeTo(positionBeforeKeyboard, 0.1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('oldest chat message stays clear of the fixed header', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    final longMessage = List.filled(60, 'long message').join(' ');
    for (var index = 0; index < 8; index++) {
      await tester.enterText(find.byType(TextField), '$index $longMessage');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
    }

    final listFinder = find.byKey(const ValueKey('chat-message-list'));
    await tester.drag(listFinder, const Offset(0, 2000));
    await tester.pumpAndSettle();

    final oldestMessage = tester.getRect(
      find.byKey(const ValueKey('chat-message-bubble-0')),
    );
    final header = tester.getRect(
      find.byKey(const ValueKey('chat-header-actions-capsule')),
    );
    expect(oldestMessage.top, greaterThanOrEqualTo(header.bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('scrolling chat while keyboard is open keeps focus', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() {
      tester.view.resetViewInsets();
      tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(MaterialApp(home: _testRoomChatWithFakeServices()));

    final longMessage = List.generate(40, (index) => 'message$index').join(' ');
    for (var index = 0; index < 12; index++) {
      await tester.enterText(find.byType(TextField), '$index $longMessage');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
    }

    final fieldFinder = find.byKey(const ValueKey('composer-text-field'));
    await tester.tap(fieldFinder);
    await tester.pump();
    final focusNode = tester.widget<TextField>(fieldFinder).focusNode!;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    final newestMessage = tester.getRect(
      find.byKey(const ValueKey('chat-message-bubble-22')),
    );
    final composer = tester.getRect(
      find.byKey(const ValueKey('chat-composer-capsule')),
    );
    expect(newestMessage.bottom, lessThanOrEqualTo(composer.top));

    await tester.enterText(
      fieldFinder,
      'draft line one\ndraft line two\ndraft line three\ndraft line four',
    );
    await tester.pumpAndSettle();
    final resizedComposer = tester.getRect(
      find.byKey(const ValueKey('chat-composer-capsule')),
    );
    final newestMessageAfterResize = tester.getRect(
      find.byKey(const ValueKey('chat-message-bubble-22')),
    );
    expect(
      newestMessageAfterResize.bottom,
      lessThanOrEqualTo(resizedComposer.top),
    );

    await tester.drag(
      find.byKey(const ValueKey('chat-message-list')),
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isTrue);
    expect(tester.view.viewInsets.bottom, 300);

    await tester.tapAt(const Offset(4, 400));
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isFalse);
    expect(tester.view.viewInsets.bottom, 300);
    expect(tester.takeException(), isNull);
  });

  testWidgets('opens the separate privacy page from the combined section', (
    tester,
  ) async {
    await _pumpCheyaApp(tester);
    await _enterPin(tester, '221208');
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-privacy-policy')));
    await tester.pumpAndSettle();

    expect(find.text('Privacy Policy'), findsOneWidget);
    expect(find.text('Private storage'), findsOneWidget);
    expect(find.text('Your privacy matters.'), findsOneWidget);
    expect(
      find.textContaining('private, user-specific database'),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.text('Effective October 22, 2026'),
      240,
    );
    expect(find.text('Effective October 22, 2026'), findsOneWidget);
    expect(find.byType(CupertinoNavigationBar), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('About page stays separate from the privacy policy', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: SettingsScreen(appPreferences: _testPreferences())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-about')));
    await tester.pumpAndSettle();

    expect(find.text('About'), findsOneWidget);
    expect(find.text('CheyaVerse'), findsOneWidget);
    expect(find.text('Version 1.0.0'), findsOneWidget);
    expect(find.text('A space for your conversations'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Made with care by Neverlabs'),
      240,
    );
    expect(find.text('Made with care by Neverlabs'), findsOneWidget);
    expect(find.text('Private storage'), findsNothing);
    expect(find.byType(CupertinoNavigationBar), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('privacy page has no Terms of Service link', (tester) async {
    await _pumpCheyaApp(tester);
    await _enterPin(tester, '221208');
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Privacy Policy'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Effective October 22, 2026'),
      300,
    );

    expect(find.text('Back to home'), findsNothing);
    expect(find.text('Terms of Service'), findsNothing);
    expect(find.text('neverlabs4@gmail.com'), findsWidgets);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Privacy Policy'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Ask a question opens the configured email address', (
    tester,
  ) async {
    Uri? launchedUri;
    await _pumpCheyaApp(
      tester,
      _testApp(
        uriLauncher: (uri) async {
          launchedUri = uri;
          return true;
        },
      ),
    );
    await _enterPin(tester, '221208');
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Terms of Service'), findsNothing);
    final askQuestionTile = find.byKey(const ValueKey('settings-ask-question'));
    await tester.ensureVisible(askQuestionTile);
    await tester.pumpAndSettle();
    await tester.tap(askQuestionTile);
    await tester.pumpAndSettle();

    expect(launchedUri, Uri(scheme: 'mailto', path: 'neverlabs4@gmail.com'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('voice recording can be cancelled and discards its cache file', (
    tester,
  ) async {
    final recorder = _FakeVoiceNoteRecorder();
    final fileStore = _FakeVoiceNoteFileStore(recorder);
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          apiKeyStore: _FakeGeminiApiKeyStore(),
          voiceNoteRecorderFactory: () => recorder,
          voiceNoteTemporaryDirectoryProvider: () async => Directory.systemTemp,
          voiceNoteFileStore: fileStore,
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('composer-mic-button')));
    await tester.pump();
    await _pumpVoiceRecording(tester);
    expect(
      find.byKey(const ValueKey('voice-recording-cancel-button')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('voice-recording-timer')), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('voice-recording-cancel-button')),
    );
    await tester.pumpAndSettle();

    expect(recorder.cancelCount, 1);
    expect(fileStore.deleted, isTrue);
    expect(find.byKey(const ValueKey('chat-message-bubble-0')), findsNothing);
    expect(find.byKey(const ValueKey('composer-mic-button')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('voice recording sends a temporary playable audio bubble', (
    tester,
  ) async {
    final recorder = _FakeVoiceNoteRecorder();
    final fileStore = _FakeVoiceNoteFileStore(recorder);
    final player = _FakeVoiceNotePlayer();
    final messageStore = _FakeChatMessageStore();
    final apiKeyStore = _FakeGeminiApiKeyStore()
      ..apiKeys = ['bad-api-key', 'test-api-key'];
    var sendSoundCount = 0;
    var receiveSoundCount = 0;
    final gemini = _FakeGeminiChatService()
      ..failuresByApiKey['bad-api-key'] = const GeminiApiException(
        'Gemini error (429): rate limit',
      );
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          onSendSound: () async {
            expect(messageStore.messages, hasLength(1));
            expect(messageStore.messages.single.type, 'voice_note');
            sendSoundCount++;
          },
          onReceiveSound: () async => receiveSoundCount++,
          chatMessageStore: messageStore,
          apiKeyStore: apiKeyStore,
          geminiChatService: gemini,
          voiceNoteRecorderFactory: () => recorder,
          voiceNoteTemporaryDirectoryProvider: () async => Directory.systemTemp,
          voiceNoteFileStore: fileStore,
          voiceNotePlayerFactory: () => player,
        ),
      ),
    );
    final visualizeButton = find.byKey(
      const ValueKey('composer-visualize-button'),
    );
    final visualizeSize = tester.getSize(visualizeButton);
    await tester.tap(find.byKey(const ValueKey('composer-mic-button')));
    await tester.pump();
    await _pumpVoiceRecording(tester);
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    final recordingTimer = tester.widget<Text>(
      find.byKey(const ValueKey('voice-recording-timer')),
    );
    expect(recordingTimer.data, matches(RegExp(r'^0:\d\d,[0-9]$')));
    final composerCapsule = tester.getRect(
      find.byKey(const ValueKey('chat-composer-capsule')),
    );
    final sendButton = tester.getRect(
      find.byKey(const ValueKey('voice-recording-send-button')),
    );
    expect(sendButton.center.dx, closeTo(composerCapsule.right - 25, 1));
    expect(sendButton.width, 44);
    expect(sendButton.height, 44);
    expect(sendButton.size, visualizeSize);
    expect(
      tester
          .getRect(find.byKey(const ValueKey('voice-recording-indicator')))
          .left,
      greaterThan(composerCapsule.left + 5),
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('voice-recording-send-button')),
              matching: find.byType(Icon),
            ),
          )
          .size,
      21,
    );

    await tester.tap(find.byKey(const ValueKey('voice-recording-send-button')));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text && RegExp(r'^0:\d\d$').hasMatch(widget.data ?? ''),
      ),
      findsOneWidget,
    );
    expect(find.text('4 B'), findsOneWidget);
    expect(find.byTooltip('Play voice message'), findsOneWidget);
    expect(gemini.attemptedApiKeys, ['bad-api-key', 'test-api-key']);
    expect(gemini.voiceRequests.last.bytes, [1, 2, 3, 4]);
    expect(gemini.voiceRequests.last.mimeType, 'audio/mp4');
    expect(sendSoundCount, 1);
    expect(receiveSoundCount, 1);
    expect(
      messageStore.messages.map((message) => (message.type, message.content)),
      [('voice_note', 'Spoken voice note'), ('text', 'Voice reply')],
    );
    expect(
      find.byKey(const ValueKey('voice-recording-send-button')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('chat-message-bubble-0')), findsOneWidget);

    await tester.tap(find.byTooltip('Play voice message'));
    await tester.pump();
    expect(player.playedPath, recorder.recordingPath);
    player.emitPosition(const Duration(seconds: 1));
    await tester.pump();
    final durationText = tester.widget<Text>(
      find.byWidgetPredicate(
        (widget) => widget is Text && (widget.data ?? '').contains(' / '),
      ),
    );
    expect(durationText.data, matches(RegExp(r'^0:01 / 0:\d\d$')));
    final waveform = tester.widget<CustomPaint>(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.painter is VoiceNoteWaveformPainter,
      ),
    );
    expect(
      (waveform.painter! as VoiceNoteWaveformPainter).progress,
      greaterThan(0),
    );
    final playButtonFinder = find.byWidgetPredicate(
      (widget) =>
          widget is IconButton &&
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'voice-note-play-',
          ),
    );
    final playButton = tester.widget<IconButton>(playButtonFinder);
    expect(tester.getSize(playButtonFinder), const Size(40, 40));
    expect(
      playButton.style!.backgroundColor!.resolve({}),
      const Color(0xFFA77BD0),
    );
    final playIcon = tester.widget<CustomPaint>(
      find.descendant(
        of: playButtonFinder,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.painter is VoicePlaybackIconPainter,
        ),
      ),
    );
    expect(playIcon.size, const Size(22, 22));
    expect((playIcon.painter! as VoicePlaybackIconPainter).color, Colors.white);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('adjacent voice notes play in sequence', (tester) async {
    final recorder = _FakeVoiceNoteRecorder();
    final player = _FakeVoiceNotePlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          apiKeyStore: _FakeGeminiApiKeyStore(),
          voiceNoteRecorderFactory: () => recorder,
          voiceNoteTemporaryDirectoryProvider: () async => Directory.systemTemp,
          voiceNoteFileStore: _FakeVoiceNoteFileStore(recorder),
          voiceNotePlayerFactory: () => player,
        ),
      ),
    );

    await _recordAndSendVoiceNote(tester);
    await _recordAndSendVoiceNote(tester);
    expect(find.byTooltip('Play voice message'), findsNWidgets(2));

    await tester.tap(find.byTooltip('Play voice message').first);
    await tester.pump();
    expect(player.playedPaths, hasLength(1));
    player.completePlayback();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(player.playedPaths, hasLength(2));
    expect(player.playedPaths[1], isNot(player.playedPaths[0]));
    expect(find.byTooltip('Pause voice message'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('a message between voice notes stops sequence playback', (
    tester,
  ) async {
    final recorder = _FakeVoiceNoteRecorder();
    final player = _FakeVoiceNotePlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          apiKeyStore: _FakeGeminiApiKeyStore(),
          voiceNoteRecorderFactory: () => recorder,
          voiceNoteTemporaryDirectoryProvider: () async => Directory.systemTemp,
          voiceNoteFileStore: _FakeVoiceNoteFileStore(recorder),
          voiceNotePlayerFactory: () => player,
        ),
      ),
    );

    await _recordAndSendVoiceNote(tester);
    await tester.enterText(
      find.byKey(const ValueKey('composer-text-field')),
      'A message between the voice notes',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-send-button')));
    await tester.pumpAndSettle();
    await _recordAndSendVoiceNote(tester);

    await tester.tap(find.byTooltip('Play voice message').first);
    await tester.pump();
    player.completePlayback();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(player.playedPaths, hasLength(1));
    expect(find.byTooltip('Play voice message'), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('voice note waveform long-press and drag seeks playback', (
    tester,
  ) async {
    final recorder = _FakeVoiceNoteRecorder();
    final player = _FakeVoiceNotePlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          apiKeyStore: _FakeGeminiApiKeyStore(),
          voiceNoteRecorderFactory: () => recorder,
          voiceNoteTemporaryDirectoryProvider: () async => Directory.systemTemp,
          voiceNoteFileStore: _FakeVoiceNoteFileStore(recorder),
          voiceNotePlayerFactory: () => player,
        ),
      ),
    );
    await _recordAndSendVoiceNote(tester);

    final waveform = find.byWidgetPredicate(
      (widget) =>
          widget is SizedBox &&
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'voice-note-waveform-',
          ),
    );
    final rect = tester.getRect(waveform);
    final gesture = await tester.startGesture(rect.center);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveBy(Offset(-rect.width / 4, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(player.playedPath, recorder.recordingPath);
    expect(player.seekPositions, hasLength(greaterThanOrEqualTo(2)));
    expect(player.seekPositions.last, lessThan(player.seekPositions.first));
    expect(player.seekPositions.last, greaterThan(Duration.zero));
    final durationText = tester.widget<Text>(
      find.byWidgetPredicate(
        (widget) => widget is Text && (widget.data ?? '').contains(' / '),
      ),
    );
    expect(
      durationText.data,
      startsWith(
        '${player.seekPositions.last.inMinutes}:${(player.seekPositions.last.inSeconds % 60).toString().padLeft(2, '0')} / ',
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('voice recording reports microphone permission denial', (
    tester,
  ) async {
    final recorder = _FakeVoiceNoteRecorder()..permissionGranted = false;
    await tester.pumpWidget(
      MaterialApp(
        home: RoomChatScreen(
          onReportProblem: (_) {},
          voiceNoteRecorderFactory: () => recorder,
          voiceNoteTemporaryDirectoryProvider: () async => Directory.systemTemp,
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('composer-mic-button')));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Microphone permission was denied'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('composer-mic-button')), findsOneWidget);
    expect(recorder.cancelCount, 1);
    expect(tester.takeException(), isNull);
  });
}
