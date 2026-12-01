import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' show FontFeature, ImageFilter;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:http/http.dart' as http;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_preferences.dart';
import 'app_text.dart';
import 'app_toast.dart';
import 'chat_backend.dart';
import 'legal_page.dart';
import 'media_picker.dart';
import 'settings_page.dart';
import 'sign_in_page.dart';

const _accessCode = '221208';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CheyaApp());
}

Future<void> verifyAccessCode(String code) async {
  if (code != _accessCode) {
    throw Exception('Incorrect access PIN.');
  }
}

typedef VoiceNoteRecorderFactory = VoiceNoteRecorder Function();
typedef VoiceNoteTemporaryDirectoryProvider = Future<Directory> Function();
typedef VoiceNotePlayerFactory = VoiceNotePlayer Function();

abstract interface class VoiceNotePlayer {
  PlayerState get state;
  Stream<PlayerState> get onPlayerStateChanged;
  Stream<Duration> get onPositionChanged;
  Future<void> play(String path);
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> dispose();
}

class _PluginVoiceNotePlayer implements VoiceNotePlayer {
  _PluginVoiceNotePlayer()
    : _player = AudioPlayer(playerId: 'cheya-voice-note-playback');

  final AudioPlayer _player;

  @override
  PlayerState get state => _player.state;

  @override
  Stream<PlayerState> get onPlayerStateChanged => _player.onPlayerStateChanged;

  @override
  Stream<Duration> get onPositionChanged => _player.onPositionChanged;

  @override
  Future<void> play(String path) => _player.play(DeviceFileSource(path));

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> resume() => _player.resume();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> dispose() => _player.dispose();
}

abstract interface class VoiceNoteFileStore {
  Future<bool> exists(String path);
  Future<int> length(String path);
  Future<List<int>> readBytes(String path);
  Future<void> delete(String path);
}

abstract interface class VoiceNoteRecorder {
  Future<bool> hasPermission();
  Future<void> start(String path);
  Stream<double> amplitudeStream();
  Future<String?> stop();
  Future<void> cancel();
  Future<void> dispose();
}

class _PluginVoiceNoteRecorder implements VoiceNoteRecorder {
  final _recorder = AudioRecorder();

  @override
  Future<bool> hasPermission() => _recorder.hasPermission();

  @override
  Future<void> start(String path) => _recorder.start(
    const RecordConfig(
      encoder: AudioEncoder.aacLc,
      bitRate: 128000,
      sampleRate: 44100,
    ),
    path: path,
  );

  @override
  Stream<double> amplitudeStream() => _recorder
      .onAmplitudeChanged(const Duration(milliseconds: 100))
      .map((amplitude) => amplitude.current);

  @override
  Future<String?> stop() => _recorder.stop();

  @override
  Future<void> cancel() => _recorder.cancel();

  @override
  Future<void> dispose() => _recorder.dispose();
}

class _TemporaryVoiceNoteFileStore implements VoiceNoteFileStore {
  @override
  Future<bool> exists(String path) => File(path).exists();

  @override
  Future<int> length(String path) => File(path).length();

  @override
  Future<List<int>> readBytes(String path) => File(path).readAsBytes();

  @override
  Future<void> delete(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }
}

class _VoiceNote {
  const _VoiceNote({
    required this.id,
    required this.path,
    required this.duration,
    required this.sizeBytes,
    required this.waveform,
  });

  final String id;
  final String path;
  final Duration duration;
  final int sizeBytes;
  final List<int> waveform;
}

class _ChatMessage {
  const _ChatMessage.text({
    required this.id,
    required this.role,
    required this.text,
    required this.timestamp,
    required this.createdAtUtc,
    this.type = 'text',
    this.status = _ChatMessageStatus.sent,
    this.responseId,
  }) : voiceNote = null;

  const _ChatMessage.voice({
    required this.id,
    required _VoiceNote note,
    required this.timestamp,
    required this.createdAtUtc,
    this.text = '',
    this.status = _ChatMessageStatus.waitingForAi,
    this.responseId,
  }) : voiceNote = note,
       role = 'user',
       type = 'voice_note';

  final String id;
  final String role;
  final String? text;
  final String type;
  final String timestamp;
  final int createdAtUtc;
  final _ChatMessageStatus status;
  final String? responseId;
  final _VoiceNote? voiceNote;

  bool get isVoiceNote => type == 'voice_note';

  ChatMessageRecord toRecord() => ChatMessageRecord(
    id: id,
    role: role,
    type: type,
    content: text ?? '',
    timestamp: timestamp,
    createdAtUtc: createdAtUtc,
  );

  _ChatMessage withStatus(_ChatMessageStatus nextStatus) => isVoiceNote
      ? _ChatMessage.voice(
          id: id,
          note: voiceNote!,
          text: text ?? '',
          timestamp: timestamp,
          createdAtUtc: createdAtUtc,
          status: nextStatus,
          responseId: responseId,
        )
      : _ChatMessage.text(
          id: id,
          role: role,
          text: text!,
          timestamp: timestamp,
          createdAtUtc: createdAtUtc,
          status: nextStatus,
          responseId: responseId,
        );

  _ChatMessage withText(String nextText) => isVoiceNote
      ? _ChatMessage.voice(
          id: id,
          note: voiceNote!,
          text: nextText,
          timestamp: timestamp,
          createdAtUtc: createdAtUtc,
          status: status,
          responseId: responseId,
        )
      : _ChatMessage.text(
          id: id,
          role: role,
          text: nextText,
          timestamp: timestamp,
          createdAtUtc: createdAtUtc,
          status: status,
          responseId: responseId,
        );

  _ChatMessage withResponseId(String nextResponseId) => isVoiceNote
      ? _ChatMessage.voice(
          id: id,
          note: voiceNote!,
          text: text ?? '',
          timestamp: timestamp,
          createdAtUtc: createdAtUtc,
          status: status,
          responseId: nextResponseId,
        )
      : _ChatMessage.text(
          id: id,
          role: role,
          text: text!,
          timestamp: timestamp,
          createdAtUtc: createdAtUtc,
          status: status,
          responseId: nextResponseId,
        );

  factory _ChatMessage.fromRecord(ChatMessageRecord record) {
    final role = record.role == 'model' ? 'ai' : record.role;
    if (record.type == 'voice_note') {
      return _ChatMessage.text(
        id: record.id,
        role: role,
        text: record.content,
        timestamp: record.timestamp,
        createdAtUtc: record.createdAtUtc,
        type: 'voice_note',
      );
    }
    return _ChatMessage.text(
      id: record.id,
      role: role,
      text: record.content,
      timestamp: record.timestamp,
      createdAtUtc: record.createdAtUtc,
    );
  }
}

enum _ChatMessageStatus {
  sent,
  savingUser,
  waitingForAi,
  streamingAi,
  savingExchange,
  failedSend,
  failedSave,
}

class _StreamingMessagePersistenceException implements Exception {
  const _StreamingMessagePersistenceException(this.cause);

  final Object cause;

  @override
  String toString() => cause.toString();
}

class _ChatNotification {
  const _ChatNotification({
    required this.id,
    required this.messageId,
    required this.message,
    required this.timestamp,
  });

  final String id;
  final String messageId;
  final String message;
  final DateTime timestamp;
}

class _VoiceNotePermissionException implements Exception {
  const _VoiceNotePermissionException(this.message);

  final String message;

  @override
  String toString() => message;
}

class CheyaApp extends StatefulWidget {
  const CheyaApp({
    super.key,
    this.uriLauncher = _launchEmailUri,
    this.isBiometricsAvailable = deviceHasBiometrics,
    this.authenticateBiometrics = authenticateWithBiometrics,
    this.chatMessageStore,
    this.apiKeyStore,
    this.geminiChatService,
    this.appPreferences,
  });

  final UriLauncher uriLauncher;
  final BiometricAvailabilityChecker isBiometricsAvailable;
  final BiometricAuthenticator authenticateBiometrics;
  final ChatMessageStore? chatMessageStore;
  final GeminiApiKeyStore? apiKeyStore;
  final GeminiChatService? geminiChatService;
  final AppPreferences? appPreferences;

  static Future<bool> _launchEmailUri(Uri uri) {
    return launchUrl(uri, mode: LaunchMode.externalNonBrowserApplication);
  }

  @override
  State<CheyaApp> createState() => _CheyaAppState();
}

class _CheyaAppState extends State<CheyaApp> {
  bool _preferencesLoaded = false;
  final _navigatorKey = GlobalKey<NavigatorState>();
  late final AppPreferences _appPreferences;
  final _sendSoundPlayer = AudioPlayer(playerId: 'cheya-send-notification');
  final _receiveSoundPlayer = AudioPlayer(
    playerId: 'cheya-receive-notification',
  );

  @override
  void initState() {
    super.initState();
    _appPreferences = widget.appPreferences ?? AppPreferences();
    unawaited(_loadPreferences());
  }

  Future<void> _loadPreferences() async {
    try {
      await _appPreferences.load();
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse settings',
          context: ErrorDescription('while loading app preferences'),
        ),
      );
    } finally {
      if (mounted) setState(() => _preferencesLoaded = true);
    }
  }

  @override
  void dispose() {
    unawaited(_sendSoundPlayer.dispose());
    unawaited(_receiveSoundPlayer.dispose());
    if (widget.appPreferences == null) _appPreferences.dispose();
    super.dispose();
  }

  Future<void> _playSendNotification() async {
    try {
      await _sendSoundPlayer.play(
        AssetSource('sounds/send.mp3'),
        volume: 0.8,
        ctx: AudioContext(
          android: AudioContextAndroid(
            contentType: AndroidContentType.sonification,
            usageType: AndroidUsageType.notificationCommunicationInstant,
            audioFocus: AndroidAudioFocus.none,
          ),
        ),
      );
    } on Exception catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse chat',
          context: ErrorDescription('while playing the sent-message sound'),
        ),
      );
    }
  }

  Future<void> _playReceiveNotification() async {
    try {
      await _receiveSoundPlayer.play(
        AssetSource('sounds/received.mp3'),
        volume: 0.8,
        ctx: AudioContext(
          android: AudioContextAndroid(
            contentType: AndroidContentType.sonification,
            usageType: AndroidUsageType.notificationCommunicationInstant,
            audioFocus: AndroidAudioFocus.none,
          ),
        ),
      );
    } on Exception catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse chat',
          context: ErrorDescription('while playing the received-message sound'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _appPreferences,
      builder: (context, _) {
        return MaterialApp(
          navigatorKey: _navigatorKey,
          title: 'CheyaVerse',
          debugShowCheckedModeBanner: false,
          themeMode: _appPreferences.themeMode,
          locale: Locale(_appPreferences.language.languageCode),
          supportedLocales: const [Locale('en'), Locale('id')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF438CAF),
              surface: Colors.white,
            ),
            scaffoldBackgroundColor: Colors.white,
            fontFamily: 'Roboto',
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF438CAF),
              brightness: Brightness.dark,
            ),
            scaffoldBackgroundColor: const Color(0xFF121212),
            fontFamily: 'Roboto',
          ),
          home: !_preferencesLoaded
              ? const _SplashScreen()
              : SignInPage(
                  verifyAccessCode: verifyAccessCode,
                  onPinAccepted: _enterChat,
                  isBiometricsAvailable: widget.isBiometricsAvailable,
                  authenticateBiometrics: widget.authenticateBiometrics,
                ),
        );
      },
    );
  }

  void _enterChat() {
    _navigatorKey.currentState!.pushReplacement(
      MaterialPageRoute<void>(builder: (_) => _roomChatScreen()),
    );
  }

  Widget _roomChatScreen() {
    return RoomChatScreen(
      onReportProblem: _reportProblem,
      uriLauncher: widget.uriLauncher,
      appPreferences: _appPreferences,
      onSendSound: _playSendNotification,
      onReceiveSound: _playReceiveNotification,
      chatMessageStore: widget.chatMessageStore ?? SqliteChatMessageStore(),
      apiKeyStore: widget.apiKeyStore ?? SecureGeminiApiKeyStore(),
      geminiChatService: widget.geminiChatService,
    );
  }

  void _reportProblem(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: colors.surface,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                appText(context, 'Report a problem', 'Laporkan masalah'),
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                appText(context, 'Describe the issue', 'Jelaskan masalah'),
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('report-description-field'),
                minLines: 3,
                maxLines: 4,
                textAlignVertical: TextAlignVertical.top,
                decoration: InputDecoration(
                  hintText: appText(
                    context,
                    'Describe what happened...',
                    'Ceritakan masalah yang terjadi...',
                  ),
                  alignLabelWithHint: true,
                  filled: true,
                  fillColor: colors.surfaceContainerLowest,
                  contentPadding: const EdgeInsets.all(14),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: colors.outlineVariant),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: colors.outlineVariant),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: colors.primary),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                key: const ValueKey('report-attachment-grid'),
                height: 88,
                child: GridView.builder(
                  scrollDirection: Axis.horizontal,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 1,
                    mainAxisExtent: 112,
                    mainAxisSpacing: 8,
                  ),
                  itemCount: 1,
                  itemBuilder: (context, index) => OutlinedButton(
                    key: const ValueKey('report-add-media-button'),
                    onPressed: () {},
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.all(8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      side: BorderSide(color: colors.outlineVariant),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(CupertinoIcons.plus, size: 20),
                        const SizedBox(height: 4),
                        Text(
                          appText(context, 'Add media', 'Tambah media'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(context),
                  style: FilledButton.styleFrom(
                    side: BorderSide(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? Colors.white
                          : Colors.black,
                    ),
                  ),
                  child: Text(appText(context, 'Done', 'Selesai')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: ClipOval(
                  child: Image(
                    key: ValueKey('app-splash-logo'),
                    image: AssetImage('assets/logo.png'),
                    width: 132,
                    height: 132,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.only(bottom: 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    appText(context, 'from', 'dari'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 14,
                      letterSpacing: 0.4,
                    ),
                  ),
                  SizedBox(height: 8),
                  Image(
                    key: ValueKey('app-splash-brand'),
                    image: AssetImage('assets/brand.png'),
                    width: 148,
                    fit: BoxFit.contain,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class RoomChatScreen extends StatefulWidget {
  const RoomChatScreen({
    super.key,
    required this.onReportProblem,
    this.onSendSound,
    this.onReceiveSound,
    this.uriLauncher,
    this.appPreferences,
    this.voiceNoteRecorderFactory,
    this.voiceNoteTemporaryDirectoryProvider,
    this.voiceNoteFileStore,
    this.voiceNotePlayerFactory,
    this.chatMessageStore,
    this.apiKeyStore,
    this.apiFailureCache,
    this.geminiChatService,
    this.linkPreviewLoader,
  });

  final ValueChanged<BuildContext> onReportProblem;
  final Future<void> Function()? onSendSound;
  final Future<void> Function()? onReceiveSound;
  final UriLauncher? uriLauncher;
  final AppPreferences? appPreferences;
  final VoiceNoteRecorderFactory? voiceNoteRecorderFactory;
  final VoiceNoteTemporaryDirectoryProvider?
  voiceNoteTemporaryDirectoryProvider;
  final VoiceNoteFileStore? voiceNoteFileStore;
  final VoiceNotePlayerFactory? voiceNotePlayerFactory;
  final ChatMessageStore? chatMessageStore;
  final GeminiApiKeyStore? apiKeyStore;
  final GeminiApiFailureCache? apiFailureCache;
  final GeminiChatService? geminiChatService;
  final ChatLinkPreviewLoader? linkPreviewLoader;

  @override
  State<RoomChatScreen> createState() => _RoomChatScreenState();
}

class ChatLinkPreview {
  const ChatLinkPreview({
    required this.title,
    required this.description,
    this.imageUrl,
  });

  final String title;
  final String description;
  final String? imageUrl;
}

typedef ChatLinkPreviewLoader = Future<ChatLinkPreview> Function(Uri uri);

Future<ChatLinkPreview> _loadChatLinkPreview(
  Uri uri, {
  int redirectCount = 0,
}) async {
  if (!_isSafeChatPreviewUri(uri)) {
    throw const FormatException('This URL cannot be previewed.');
  }
  if (redirectCount > 3) {
    throw const FormatException('The link redirects too many times.');
  }
  final client = http.Client();
  try {
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['user-agent'] = 'CheyaVerse/1.0 link preview';
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 8));
    if (response.statusCode >= 300 && response.statusCode < 400) {
      final location = response.headers['location'];
      await response.stream.drain<void>();
      if (location == null) {
        throw const FormatException('The preview redirect has no destination.');
      }
      final redirectedUri = uri.resolve(location);
      if (!_isSafeChatPreviewUri(redirectedUri)) {
        throw const FormatException('This URL cannot be previewed.');
      }
      return await _loadChatLinkPreview(
        redirectedUri,
        redirectCount: redirectCount + 1,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.drain<void>();
      throw HttpException(
        'The link preview request failed (${response.statusCode}).',
        uri: uri,
      );
    }
    final contentType = response.headers['content-type'] ?? '';
    if (!contentType.toLowerCase().contains('text/html')) {
      await response.stream.drain<void>();
      throw const FormatException('The URL does not contain a web page.');
    }

    final iterator = StreamIterator<List<int>>(
      response.stream.timeout(const Duration(seconds: 8)),
    );
    final htmlBytes = BytesBuilder(copy: false);
    var totalBytes = 0;
    while (totalBytes < 512 * 1024 && await iterator.moveNext()) {
      final chunk = iterator.current;
      final remaining = 512 * 1024 - totalBytes;
      final acceptedLength = math.min(chunk.length, remaining);
      htmlBytes.add(chunk.sublist(0, acceptedLength));
      totalBytes += acceptedLength;
    }
    await iterator.cancel();
    final html = utf8.decode(htmlBytes.takeBytes(), allowMalformed: true);
    final metadata = <String, String>{};
    for (final tag in RegExp(
      r'<meta\b[^>]*>',
      caseSensitive: false,
    ).allMatches(html)) {
      final attributes = <String, String>{};
      for (final attribute in RegExp(
        r"""([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))""",
        caseSensitive: false,
      ).allMatches(tag.group(0)!)) {
        attributes[attribute.group(1)!.toLowerCase()] =
            attribute.group(2) ?? attribute.group(3) ?? attribute.group(4)!;
      }
      final key = (attributes['property'] ?? attributes['name'] ?? '')
          .toLowerCase();
      final value = attributes['content'];
      if (key.isNotEmpty && value != null) metadata[key] = value;
    }
    final titleTag = RegExp(
      r'<title[^>]*>([\s\S]*?)</title>',
      caseSensitive: false,
    ).firstMatch(html)?.group(1);
    final title = _decodeChatHtml(
      metadata['og:title'] ?? metadata['twitter:title'] ?? titleTag ?? uri.host,
    ).trim();
    final description = _decodeChatHtml(
      metadata['og:description'] ?? metadata['description'] ?? '',
    ).trim();
    final rawImage = metadata['og:image'] ?? metadata['twitter:image'];
    final imageUri = rawImage == null ? null : uri.resolve(rawImage);
    return ChatLinkPreview(
      title: title.isEmpty ? uri.host : title,
      description: description,
      imageUrl: imageUri != null && _isSafeChatPreviewUri(imageUri)
          ? imageUri.toString()
          : null,
    );
  } finally {
    client.close();
  }
}

bool _isSafeChatPreviewUri(Uri uri) {
  if ((uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local')) {
    return false;
  }
  final address = InternetAddress.tryParse(host);
  if (address == null) return true;
  if (address.isLoopback ||
      address.isLinkLocal ||
      address.address == '0.0.0.0' ||
      address.address == '::') {
    return false;
  }
  if (address.type == InternetAddressType.IPv4) {
    final octets = host.split('.').map(int.tryParse).toList();
    if (octets.length != 4 || octets.any((octet) => octet == null)) {
      return false;
    }
    final first = octets[0]!;
    final second = octets[1]!;
    if (first == 10 ||
        first == 127 ||
        first == 0 ||
        first >= 224 ||
        (first == 169 && second == 254) ||
        (first == 172 && second >= 16 && second <= 31) ||
        (first == 192 && second == 168) ||
        (first == 100 && second >= 64 && second <= 127)) {
      return false;
    }
  } else if (address.type == InternetAddressType.IPv6) {
    final normalized = address.address.toLowerCase();
    if (normalized.startsWith('fc') ||
        normalized.startsWith('fd') ||
        normalized.startsWith('fe80')) {
      return false;
    }
  }
  return true;
}

String _decodeChatHtml(String value) => value
    .replaceAll(RegExp(r'<[^>]+>'), ' ')
    .replaceAllMapped(
      RegExp(
        r'&(#x[\da-f]+|#\d+|amp|quot|apos|lt|gt|nbsp);',
        caseSensitive: false,
      ),
      (match) {
        final entity = match.group(1)!;
        if (entity.startsWith('#x')) {
          return String.fromCharCode(int.parse(entity.substring(2), radix: 16));
        }
        if (entity.startsWith('#')) {
          return String.fromCharCode(int.parse(entity.substring(1)));
        }
        return switch (entity.toLowerCase()) {
          'amp' => '&',
          'quot' => '"',
          'apos' => "'",
          'lt' => '<',
          'gt' => '>',
          'nbsp' => ' ',
          _ => match.group(0)!,
        };
      },
    )
    .replaceAll(RegExp(r'\s+'), ' ');

String _markdownToPlainText(String markdown) {
  String renderNode(md.Node node) {
    if (node case final md.Text text) return text.text;
    if (node case final md.Element element) {
      if (element.tag == 'img') return element.attributes['alt'] ?? '';
      if (element.tag == 'br') return '\n';
      if (element.tag == 'hr') return '';

      final content = (element.children ?? const <md.Node>[])
          .map(renderNode)
          .join();
      if (element.tag == 'li') return '• ${content.trim()}';
      if (const {
        'blockquote',
        'div',
        'h1',
        'h2',
        'h3',
        'h4',
        'h5',
        'h6',
        'p',
        'pre',
      }.contains(element.tag)) {
        return content.trim();
      }
      return content;
    }
    return '';
  }

  return md.Document()
      .parseLines(markdown.split('\n'))
      .map(renderNode)
      .where((text) => text.trim().isNotEmpty)
      .join('\n')
      .replaceAll(RegExp(r'[ \t]+\n'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

class _ChatLinkPreviewCard extends StatefulWidget {
  const _ChatLinkPreviewCard({required this.uri, required this.loader});

  final Uri uri;
  final ChatLinkPreviewLoader loader;

  @override
  State<_ChatLinkPreviewCard> createState() => _ChatLinkPreviewCardState();
}

class _ChatLinkPreviewCardState extends State<_ChatLinkPreviewCard> {
  late Future<ChatLinkPreview> _preview;

  @override
  void initState() {
    super.initState();
    _preview = widget.loader(widget.uri);
  }

  @override
  void didUpdateWidget(covariant _ChatLinkPreviewCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri || oldWidget.loader != widget.loader) {
      _preview = widget.loader(widget.uri);
    }
  }

  Future<void> _openLink() async {
    if (!await launchUrl(widget.uri, mode: LaunchMode.externalApplication) &&
        mounted) {
      showAppToast(
        context,
        appText(context, 'Could not open this link', 'Link ini gagal dibuka'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FutureBuilder<ChatLinkPreview>(
      future: _preview,
      builder: (context, snapshot) {
        final preview = snapshot.data;
        return Material(
          color: colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: colors.outlineVariant),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('chat-link-preview-${widget.uri.host}'),
            onTap: _openLink,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (preview?.imageUrl case final imageUrl?)
                  SizedBox(
                    height: 190,
                    child: Image.network(
                      imageUrl,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) => ColoredBox(
                        color: colors.surfaceContainerHighest,
                        child: Icon(
                          LucideIcons.imageOff,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                else if (snapshot.connectionState != ConnectionState.done)
                  SizedBox(
                    height: 150,
                    child: ColoredBox(
                      color: colors.surfaceContainerHighest,
                      child: const Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        preview?.title ??
                            (snapshot.hasError
                                ? appText(
                                    context,
                                    'Preview unavailable',
                                    'Pratinjau tidak tersedia',
                                  )
                                : widget.uri.host),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                        ),
                      ),
                      if (preview?.description case final description?
                          when description.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          description,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurfaceVariant,
                            fontSize: 13,
                            height: 1.35,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              widget.uri.host,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.primary,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          Icon(
                            LucideIcons.externalLink,
                            size: 16,
                            color: colors.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RoomChatScreenState extends State<RoomChatScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  final _messageController = TextEditingController();
  final _composerMultiline = ValueNotifier<bool>(false);
  final _composerHasMessage = ValueNotifier<bool>(false);
  final _composerFocusNode = FocusNode();
  final _composerInputKey = GlobalKey();
  final _composerContentKey = GlobalKey();
  final _notificationButtonKey = GlobalKey();
  final _notificationPanelKey = GlobalKey();
  final _messages = <_ChatMessage>[];
  final _chatNotifications = <_ChatNotification>[];
  final _messageScrollController = ScrollController();
  final _messagesNeedingCleanup = <String>{};
  final _unreadNotificationIds = <String>{};
  final _copiedAiMessageIds = <String>{};
  final Map<String, Timer> _copiedAiMessageTimers = {};
  Future<void> _textSendQueue = Future<void>.value();
  int _nextApiKeyIndex = 0;
  Set<String> _failedApiKeyFingerprints = {};
  Future<void> _failedApiKeysLoaded = Future<void>.value();
  late final ChatMessageStore _chatMessageStore;
  late final GeminiApiKeyStore _apiKeyStore;
  late final GeminiApiFailureCache _apiFailureCache;
  late final GeminiChatService _geminiChatService;
  late final GeminiRestChatService? _ownedGeminiChatService;
  late final VoiceNotePlayer _voiceNotePlayer;
  final _expandedMessages = <int>{};
  final List<PickedMedia> _selectedMedia = [];
  final _attachmentMenuLink = LayerLink();
  final _voiceRecordingStopwatch = Stopwatch();
  final _voiceRecordingAmplitudes = <double>[];
  StreamSubscription<double>? _voiceAmplitudeSubscription;
  StreamSubscription<PlayerState>? _voicePlayerStateSubscription;
  StreamSubscription<Duration>? _voicePositionSubscription;
  VoiceNoteRecorder? _voiceNoteRecorder;
  Timer? _voiceRecordingTimer;
  String? _voiceRecordingPath;
  String? _activeVoiceNoteId;
  Duration _voiceRecordingElapsed = Duration.zero;
  bool _isStartingVoiceRecording = false;
  bool _isRecordingVoiceNote = false;
  bool _isFinishingVoiceNote = false;
  bool _voiceRecordingCancelled = false;
  bool _isVoiceNotePlaying = false;
  bool _isPreparingVoiceNoteScrub = false;
  bool _isVoiceNoteSeeking = false;
  bool _isUnwindMode = false;
  Duration? _pendingVoiceSeekPosition;
  Duration _voicePlaybackPosition = Duration.zero;
  bool _recordingPulseOn = true;
  set _hasMessage(bool value) => _composerHasMessage.value = value;
  double _composerAvailableWidth = 0;
  double _previousKeyboardHeight = 0;
  OverlayEntry? _attachmentMenuEntry;
  bool _notificationsOpen = false;
  bool? _apiKeyConfigured;
  bool _isLoadingChatHistory = true;
  bool _isPositioningLoadedHistory = false;
  bool _preserveMessageBottomOnKeyboardOpen = false;
  double _messageBottomPadding = 72;
  bool _showScrollToBottom = false;

  void _syncMessageBottomPadding({bool preserveBottom = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final renderObject = _composerContentKey.currentContext
          ?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) return;

      final bottomPadding = (renderObject.size.height + 22)
          .clamp(72.0, double.infinity)
          .toDouble();
      final paddingChanged = (_messageBottomPadding - bottomPadding).abs() >= 1;
      if (paddingChanged) {
        setState(() => _messageBottomPadding = bottomPadding);
      }
      if (preserveBottom) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_messageScrollController.hasClients) {
            _messageScrollController.jumpTo(
              _messageScrollController.position.maxScrollExtent,
            );
          }
          _preserveMessageBottomOnKeyboardOpen = false;
        });
      }
    });
  }

  void _updateScrollToBottomVisibility() {
    if (!_messageScrollController.hasClients || _isPositioningLoadedHistory) {
      return;
    }
    final shouldShow =
        _messages.isNotEmpty &&
        _messageScrollController.position.extentAfter > 48;
    if (_showScrollToBottom != shouldShow && mounted) {
      setState(() => _showScrollToBottom = shouldShow);
    }
  }

  bool get _isAiBusy => _messages.any(
    (message) => {
      _ChatMessageStatus.savingUser,
      _ChatMessageStatus.waitingForAi,
      _ChatMessageStatus.streamingAi,
      _ChatMessageStatus.savingExchange,
    }.contains(message.status),
  );

  void _scrollToLatestMessage() {
    if (!_messageScrollController.hasClients) return;
    _composerFocusNode.unfocus();
    _messageScrollController.animateTo(
      _messageScrollController.position.maxScrollExtent,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
    );
  }

  void _dismissNotificationsOutsidePanel(PointerDownEvent event) {
    if (!_notificationsOpen) return;
    final position = event.position;
    bool containsTap(GlobalKey key) {
      final renderObject = key.currentContext?.findRenderObject();
      return renderObject is RenderBox &&
          renderObject.attached &&
          renderObject.size.contains(renderObject.globalToLocal(position));
    }

    final tappedPanel = containsTap(_notificationPanelKey);
    final tappedButton = containsTap(_notificationButtonKey);
    if (!tappedPanel && !tappedButton) {
      setState(() => _notificationsOpen = false);
    }
  }

  double _composerTextWidth(double availableWidth, bool hasMessage) =>
      (availableWidth - 38 - (hasMessage ? 40 : 80) - 20)
          .clamp(1.0, double.infinity)
          .toDouble();

  void _handleComposerChanged(String value) {
    final hasMessage = value.trim().isNotEmpty || _selectedMedia.isNotEmpty;
    _hasMessage = hasMessage;
    final wasAtBottom =
        _messageScrollController.hasClients &&
        _messageScrollController.position.extentAfter <= 1;
    final textPainter =
        TextPainter(
          text: TextSpan(text: value, style: const TextStyle(fontSize: 16)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 4,
        )..layout(
          maxWidth: _composerTextWidth(_composerAvailableWidth, hasMessage),
        );
    final isMultiline =
        value.isNotEmpty && textPainter.computeLineMetrics().length > 1;
    if (_composerMultiline.value != isMultiline) {
      _preserveMessageBottomOnKeyboardOpen = wasAtBottom;
      _composerMultiline.value = isMultiline;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _chatMessageStore = widget.chatMessageStore ?? SqliteChatMessageStore();
    _apiKeyStore = widget.apiKeyStore ?? SecureGeminiApiKeyStore();
    _apiFailureCache = widget.apiFailureCache ?? GeminiApiFailureCache();
    _ownedGeminiChatService = widget.geminiChatService == null
        ? GeminiRestChatService()
        : null;
    _geminiChatService = widget.geminiChatService ?? _ownedGeminiChatService!;
    _voiceNotePlayer =
        widget.voiceNotePlayerFactory?.call() ?? _PluginVoiceNotePlayer();
    unawaited(_loadChatMessages());
    unawaited(_refreshApiKeyStatus());
    _failedApiKeysLoaded = _loadFailedApiKeyCache();
    _voicePlayerStateSubscription = _voiceNotePlayer.onPlayerStateChanged
        .listen((state) {
          if (!mounted) return;
          if (state == PlayerState.completed) {
            _isPreparingVoiceNoteScrub = false;
            unawaited(_playNextContiguousVoiceNote());
            return;
          }
          setState(() {
            _isVoiceNotePlaying = state == PlayerState.playing;
          });
        });
    _voicePositionSubscription = _voiceNotePlayer.onPositionChanged.listen((
      position,
    ) {
      if (!mounted ||
          _activeVoiceNoteId == null ||
          _isPreparingVoiceNoteScrub) {
        return;
      }
      setState(() => _voicePlaybackPosition = position);
    });
  }

  Future<void> _loadChatMessages() async {
    unawaited(_cleanupExpiredVoiceNoteFiles());
    try {
      final records = await _chatMessageStore.getMessages();
      if (mounted) {
        _isPositioningLoadedHistory = records.isNotEmpty;
        setState(() {
          final visibleIds = _messages
              .map((message) => message.id)
              .where((id) => id.isNotEmpty)
              .toSet();
          _messages.insertAll(
            0,
            records
                .where(
                  (record) =>
                      {'text', 'voice_note'}.contains(record.type) &&
                      !visibleIds.contains(record.id),
                )
                .map(_ChatMessage.fromRecord),
          );
          _isLoadingChatHistory = false;
        });
        if (records.isNotEmpty) {
          _jumpToLatestAfterHistoryLoad();
        }
      }
    } catch (error) {
      if (mounted) {
        _addChatNotification(
          messageId: '',
          message:
              '${appText(context, 'Could not load local chat history', 'Riwayat chat lokal gagal dimuat')}: $error',
        );
      }
    } finally {
      if (mounted && _isLoadingChatHistory) {
        setState(() => _isLoadingChatHistory = false);
      }
    }
  }

  void _jumpToLatestAfterHistoryLoad() {
    var framesRemaining = 8;
    var stableFrames = 0;

    void positionAtLatest() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_messageScrollController.hasClients) {
          _isPositioningLoadedHistory = false;
          return;
        }
        final position = _messageScrollController.position;
        position.jumpTo(position.maxScrollExtent);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_messageScrollController.hasClients) {
            _isPositioningLoadedHistory = false;
            return;
          }
          final currentPosition = _messageScrollController.position;
          if (currentPosition.extentAfter <= 1) {
            stableFrames++;
          } else {
            stableFrames = 0;
          }
          framesRemaining--;
          if (stableFrames < 2 && framesRemaining > 0) {
            positionAtLatest();
            return;
          }
          currentPosition.jumpTo(currentPosition.maxScrollExtent);
          _isPositioningLoadedHistory = false;
          _updateScrollToBottomVisibility();
        });
      });
    }

    positionAtLatest();
  }

  Future<void> _cleanupExpiredVoiceNoteFiles() async {
    try {
      final directory =
          await (widget.voiceNoteTemporaryDirectoryProvider?.call() ??
              getTemporaryDirectory());
      await for (final entity in directory.list()) {
        if (entity is File) {
          final fileName = entity.uri.pathSegments.last;
          if (fileName.startsWith('cheya-voice-note-') &&
              fileName.endsWith('.m4a')) {
            await entity.delete();
          }
        }
      }
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription(
            'while clearing expired voice-note cache files',
          ),
        ),
      );
    }
  }

  Future<void> _refreshApiKeyStatus() async {
    try {
      final apiKeys = await _readGeminiApiKeys();
      if (!mounted) return;
      setState(() => _apiKeyConfigured = apiKeys.isNotEmpty);
    } catch (error, stackTrace) {
      if (mounted) setState(() => _apiKeyConfigured = null);
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse chat',
          context: ErrorDescription('while checking Gemini key setup'),
        ),
      );
    }
  }

  Future<List<String>> _readGeminiApiKeys() async {
    final store = _apiKeyStore;
    if (store is GeminiApiKeyListStore) return store.readAll();
    final apiKey = (await store.read())?.trim();
    return apiKey == null || apiKey.isEmpty ? const [] : [apiKey];
  }

  Future<void> _loadFailedApiKeyCache() async {
    try {
      final fingerprints = await _apiFailureCache.readFailedKeyFingerprints();
      if (mounted) {
        setState(() => _failedApiKeyFingerprints = fingerprints);
      }
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse chat',
          context: ErrorDescription('while reading failed Gemini API keys'),
        ),
      );
      if (mounted) {
        _addChatNotification(
          messageId: '',
          message:
              '${appText(context, 'Could not load the Gemini API failure cache', 'Cache kegagalan API Gemini gagal dimuat')}: $error',
        );
      }
    }
  }

  Future<List<String>> _readAvailableGeminiApiKeys() async {
    await _failedApiKeysLoaded;
    final apiKeys = await _readGeminiApiKeys();
    await _apiFailureCache.retainConfiguredKeys(apiKeys);
    final failedFingerprints = await _apiFailureCache
        .readFailedKeyFingerprints();
    if (mounted && !setEquals(_failedApiKeyFingerprints, failedFingerprints)) {
      setState(() => _failedApiKeyFingerprints = failedFingerprints);
    }
    return apiKeys
        .where(
          (apiKey) => !failedFingerprints.contains(
            _apiFailureCache.fingerprint(apiKey),
          ),
        )
        .toList(growable: false);
  }

  Future<T> _withApiKeyFallback<T>(
    List<String> apiKeys,
    Future<T> Function(String apiKey) request,
  ) async {
    if (apiKeys.isEmpty) {
      throw const GeminiApiException('No Gemini API keys are configured.');
    }
    final startIndex = _nextApiKeyIndex % apiKeys.length;
    Object? lastError;
    for (var attempt = 0; attempt < apiKeys.length; attempt++) {
      final index = (startIndex + attempt) % apiKeys.length;
      try {
        final result = await request(apiKeys[index]);
        _nextApiKeyIndex = (index + 1) % apiKeys.length;
        return result;
      } catch (error) {
        if (error is _StreamingMessagePersistenceException) rethrow;
        lastError = error;
        try {
          await _apiFailureCache.markFailed(apiKeys[index]);
          if (mounted) {
            final fingerprint = _apiFailureCache.fingerprint(apiKeys[index]);
            setState(() => _failedApiKeyFingerprints.add(fingerprint));
          }
        } catch (cacheError, stackTrace) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: cacheError,
              stack: stackTrace,
              library: 'CheyaVerse chat',
              context: ErrorDescription(
                'while caching a failed Gemini API key',
              ),
            ),
          );
        }
      }
    }
    _nextApiKeyIndex = (startIndex + 1) % apiKeys.length;
    throw GeminiApiException(
      'All configured Gemini API keys failed. Last error: $lastError',
    );
  }

  Future<ChatMessageRecord> _generateStreamingReply({
    required List<String> apiKeys,
    required List<ChatMessageRecord> conversation,
  }) async {
    final aiMessageId = createUuidV4();
    var didPlayReceiveSound = false;
    return _withApiKeyFallback(apiKeys, (apiKey) async {
      ChatMessageRecord? baseRecord;
      final streamedText = StringBuffer();
      final typingCharacters = <String>[];
      var visibleCharacterCount = 0;
      var streamFinished = false;
      var lastRevealAt = Duration.zero;
      final typingDone = Completer<void>();
      var isPersisted = false;
      var insertionScheduled = false;
      Object? persistenceError;
      var persistenceQueue = Future<void>.value();
      late final Ticker typingTicker;

      void renderVisibleText() {
        if (!mounted || baseRecord == null) return;
        final visibleText = typingCharacters.take(visibleCharacterCount).join();
        final followLatest =
            _messageScrollController.hasClients &&
            _messageScrollController.position.extentAfter <= 48;
        final visibleRecord = ChatMessageRecord(
          id: aiMessageId,
          role: 'model',
          type: 'text',
          content: visibleText,
          timestamp: baseRecord!.timestamp,
          createdAtUtc: baseRecord!.createdAtUtc,
        );
        final aiIndex = _messages.indexWhere(
          (entry) => entry.id == aiMessageId,
        );
        setState(() {
          if (aiIndex < 0) {
            _messages.add(
              _ChatMessage.fromRecord(visibleRecord)
                  .withStatus(_ChatMessageStatus.streamingAi),
            );
          } else {
            _messages[aiIndex] = _messages[aiIndex]
                .withText(visibleText)
                .withStatus(_ChatMessageStatus.streamingAi);
          }
        });
        if (!didPlayReceiveSound && visibleText.isNotEmpty) {
          didPlayReceiveSound = true;
          final playReceiveSound = widget.onReceiveSound;
          if (playReceiveSound != null) unawaited(playReceiveSound());
        }
        if (followLatest) _keepStreamingReplyVisible();
      }

      const revealInterval = Duration(milliseconds: 16);

      void advanceTypewriter(Duration elapsed) {
        if (!mounted) {
          typingTicker.stop();
          if (!typingDone.isCompleted) typingDone.complete();
          return;
        }
        final elapsedSinceLastReveal = elapsed - lastRevealAt;
        final charactersToReveal = visibleCharacterCount == 0
            ? 1
            : elapsedSinceLastReveal.inMicroseconds ~/
                  revealInterval.inMicroseconds;
        if (visibleCharacterCount < typingCharacters.length &&
            charactersToReveal > 0) {
          visibleCharacterCount = math.min(
            visibleCharacterCount + charactersToReveal,
            typingCharacters.length,
          );
          lastRevealAt = visibleCharacterCount == 1
              ? elapsed
              : lastRevealAt +
                    Duration(
                      microseconds:
                          revealInterval.inMicroseconds * charactersToReveal,
                    );
          renderVisibleText();
        }
        if (visibleCharacterCount == typingCharacters.length) {
          typingTicker.stop();
          if (streamFinished && !typingDone.isCompleted) {
            typingDone.complete();
          }
        }
      }

      typingTicker = createTicker(advanceTypewriter);

      void startTypewriter() {
        if (typingTicker.isActive) return;
        lastRevealAt = Duration.zero;
        typingTicker.start();
      }

      Future<void> onChunk(String chunk) {
        if (chunk.isEmpty) return Future<void>.value();
        baseRecord ??= _newTextRecord('ai', '');
        streamedText.write(chunk);
        typingCharacters.addAll(chunk.characters);
        final content = streamedText.toString();
        final nextRecord = ChatMessageRecord(
          id: aiMessageId,
          role: 'model',
          type: 'text',
          content: insertionScheduled ? content : chunk,
          timestamp: baseRecord!.timestamp,
          createdAtUtc: baseRecord!.createdAtUtc,
        );
        final insertFirstChunk = !insertionScheduled;
        insertionScheduled = true;
        persistenceQueue = persistenceQueue.then((_) async {
          if (persistenceError != null) return;
          try {
            if (insertFirstChunk) {
              await _chatMessageStore.insertStreamingAiMessage(nextRecord);
              isPersisted = true;
            } else {
              await _chatMessageStore.appendStreamingAiMessage(
                aiMessageId,
                chunk,
              );
            }
          } catch (error) {
            persistenceError = error;
          }
        });
        startTypewriter();
        return Future<void>.value();
      }

      try {
        final String reply;
        final service = _geminiChatService;
        if (service is GeminiStreamingChatService) {
          final streamingService = service as GeminiStreamingChatService;
          reply = await streamingService.generateReplyStream(
            apiKey: apiKey,
            conversation: conversation,
            onChunk: onChunk,
            userName: widget.appPreferences?.displayName ?? '',
            communicationStyle: widget.appPreferences?.communicationStyle ?? '',
            responsePreferences:
                widget.appPreferences?.responsePreferences ?? '',
            personalContext: widget.appPreferences?.personalContext ?? '',
          );
        } else {
          reply = await service.generateReply(
            apiKey: apiKey,
            conversation: conversation,
            userName: widget.appPreferences?.displayName ?? '',
            communicationStyle: widget.appPreferences?.communicationStyle ?? '',
            responsePreferences:
                widget.appPreferences?.responsePreferences ?? '',
            personalContext: widget.appPreferences?.personalContext ?? '',
          );
          await onChunk(reply);
        }
        await persistenceQueue;
        if (persistenceError != null) {
          throw _StreamingMessagePersistenceException(persistenceError!);
        }
        streamFinished = true;
        startTypewriter();
        await typingDone.future;
        typingTicker.dispose();
        if (reply.trim().isEmpty || baseRecord == null) {
          throw const GeminiApiException('Gemini returned an empty message.');
        }
        return ChatMessageRecord(
          id: aiMessageId,
          role: 'ai',
          type: 'text',
          content: stripInternalMessageTimestamps(
            streamedText.toString(),
            knownTimestamp: baseRecord!.timestamp,
          ),
          timestamp: baseRecord!.timestamp,
          createdAtUtc: baseRecord!.createdAtUtc,
        );
      } catch (error) {
        typingTicker.dispose();
        if (!typingDone.isCompleted) typingDone.complete();
        await persistenceQueue;
        final failure = persistenceError == null
            ? error
            : _StreamingMessagePersistenceException(persistenceError!);
        try {
          if (isPersisted) await _chatMessageStore.deleteMessage(aiMessageId);
        } catch (cleanupError) {
          throw _StreamingMessagePersistenceException(cleanupError);
        }
        if (mounted) {
          setState(
            () => _messages.removeWhere((entry) => entry.id == aiMessageId),
          );
        }
        if (failure is _StreamingMessagePersistenceException) throw failure;
        throw failure;
      }
    });
  }

  void _addChatNotification({
    required String messageId,
    required String message,
  }) {
    if (!mounted) return;
    setState(() {
      final notification = _ChatNotification(
        id: createUuidV4(),
        messageId: messageId,
        message: message,
        timestamp: DateTime.now(),
      );
      _chatNotifications.insert(0, notification);
      if (!_notificationsOpen) {
        _unreadNotificationIds.add(notification.id);
      }
      if (_chatNotifications.length > 20) {
        final removed = _chatNotifications.skip(20);
        _unreadNotificationIds.removeAll(removed.map((entry) => entry.id));
        _chatNotifications.removeRange(20, _chatNotifications.length);
      }
    });
  }

  void _removeNotificationsForMessage(String messageId) {
    if (!mounted) return;
    setState(() {
      final removed = _chatNotifications.where(
        (notification) => notification.messageId == messageId,
      );
      _unreadNotificationIds.removeAll(removed.map((entry) => entry.id));
      _chatNotifications.removeWhere(
        (notification) => notification.messageId == messageId,
      );
    });
  }

  void _toggleNotifications() {
    setState(() {
      _notificationsOpen = !_notificationsOpen;
      if (_notificationsOpen) _unreadNotificationIds.clear();
    });
  }

  void _updateTextMessage(String messageId, _ChatMessageStatus status) {
    if (!mounted) return;
    final index = _messages.indexWhere((message) => message.id == messageId);
    if (index < 0) return;
    setState(() => _messages[index] = _messages[index].withStatus(status));
  }

  void _updateExchangeStatuses(
    String userMessageId,
    String aiMessageId,
    _ChatMessageStatus status,
  ) {
    if (!mounted) return;
    final userIndex = _messages.indexWhere(
      (message) => message.id == userMessageId,
    );
    final aiIndex = _messages.indexWhere(
      (message) => message.id == aiMessageId,
    );
    if (userIndex < 0 || aiIndex < 0) return;
    setState(() {
      _messages[userIndex] = _messages[userIndex].withStatus(status);
      _messages[aiIndex] = _messages[aiIndex].withStatus(status);
    });
  }

  ChatMessageRecord _newTextRecord(String role, String content) {
    final now = DateTime.now();
    return ChatMessageRecord(
      id: createUuidV4(),
      role: role,
      type: 'text',
      content: content,
      timestamp: formatIndonesianTimestamp(now),
      createdAtUtc: now.toUtc().microsecondsSinceEpoch,
    );
  }

  Widget _buildMessageText(String message, int index) {
    final colors = Theme.of(context).colorScheme;
    final isUser = index >= _messages.length || _messages[index].role == 'user';
    final visibleMessage = isUser
        ? message
        : stripInternalMessageTimestamps(
            message,
            knownTimestamp: index < _messages.length
                ? _messages[index].timestamp
                : '',
          );
    final textStyle = TextStyle(
      color: isUser
          ? Theme.of(context).brightness == Brightness.dark
                ? colors.onSurface
                : Colors.white
          : colors.onSurface,
      fontSize: 12,
      height: 1.3,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final plainText = visibleMessage
            .replaceAll(RegExp(r'\[([^\]]+)\]\([^)]+\)'), r'$1')
            .replaceAll(RegExp(r'(```|~~~|[*_~`#>])'), '');
        final textPainter = TextPainter(
          text: TextSpan(text: plainText, style: textStyle),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final lineMetrics = textPainter.computeLineMetrics();
        final isLong = lineMetrics.length > 7;
        final isExpanded = _expandedMessages.contains(index);
        final markdown = MarkdownBody(
          key: ValueKey('chat-message-markdown-$index'),
          data: visibleMessage,
          styleSheet: MarkdownStyleSheet(
            p: textStyle,
            pPadding: EdgeInsets.zero,
            h1: textStyle.copyWith(fontSize: 18, fontWeight: FontWeight.w700),
            h1Padding: EdgeInsets.zero,
            h2: textStyle.copyWith(fontSize: 16, fontWeight: FontWeight.w700),
            h2Padding: EdgeInsets.zero,
            h3: textStyle.copyWith(fontSize: 14, fontWeight: FontWeight.w700),
            h3Padding: EdgeInsets.zero,
            strong: textStyle.copyWith(fontWeight: FontWeight.bold),
            em: textStyle.copyWith(fontStyle: FontStyle.italic),
            del: textStyle.copyWith(decoration: TextDecoration.lineThrough),
            code: textStyle.copyWith(
              fontFamily: 'monospace',
              backgroundColor: isUser
                  ? const Color(0xFF414248)
                  : colors.surfaceContainerHighest,
            ),
            codeblockPadding: EdgeInsets.zero,
            codeblockDecoration: const BoxDecoration(),
            blockSpacing: 4,
            listIndent: 16,
            horizontalRuleDecoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: colors.outlineVariant, width: 0.6),
              ),
            ),
          ),
          builders: {'pre': _ChatCodeBlockBuilder(isUser: isUser)},
        );
        final messageBody = isLong && isUser && !isExpanded
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRect(
                    child: SizedBox(
                      height: 7 * textStyle.fontSize! * textStyle.height!,
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minHeight: 0,
                        maxHeight: double.infinity,
                        child: markdown,
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => setState(() => _expandedMessages.add(index)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        'See more...',
                        key: ValueKey('chat-message-see-more-$index'),
                        style: textStyle.copyWith(
                          color: textStyle.color ?? Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                        maxLines: 1,
                      ),
                    ),
                  ),
                ],
              )
            : markdown;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            messageBody,
            if (!isUser) ..._buildLinkPreviews(visibleMessage),
          ],
        );
      },
    );
  }

  Widget _buildAiMessageActions(int index, {required double width}) {
    final theme = Theme.of(context);
    final iconColor = theme.brightness == Brightness.light
        ? Colors.grey.shade600
        : theme.colorScheme.onSurfaceVariant;
    final messageId = index < _messages.length ? _messages[index].id : null;
    final isCopied =
        messageId != null && _copiedAiMessageIds.contains(messageId);
    Widget actionButton({
      required String key,
      required String tooltip,
      required IconData icon,
      VoidCallback? onPressed,
      AlignmentGeometry alignment = Alignment.center,
    }) {
      return IconButton(
        key: ValueKey(key),
        onPressed: onPressed ?? () {},
        tooltip: tooltip,
        style: IconButton.styleFrom(
          fixedSize: const Size(32, 36),
          minimumSize: const Size(32, 36),
          maximumSize: const Size(32, 36),
          padding: EdgeInsets.zero,
          iconSize: 18,
          alignment: alignment,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: Icon(icon, size: 18, color: iconColor),
      );
    }

    return SizedBox(
      key: ValueKey('chat-ai-actions-$index'),
      width: width,
      child: Row(
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              actionButton(
                key: 'chat-ai-like-$index',
                tooltip: 'Like',
                icon: Icons.thumb_up_alt_outlined,
              ),
              const SizedBox(width: 4),
              actionButton(
                key: 'chat-ai-dislike-$index',
                tooltip: 'Dislike',
                icon: Icons.thumb_down_alt_outlined,
              ),
              const SizedBox(width: 4),
              actionButton(
                key: 'chat-ai-copy-$index',
                tooltip: isCopied ? 'Copied' : 'Copy',
                icon: isCopied
                    ? Icons.check_rounded
                    : Icons.content_copy_rounded,
                onPressed: () => _copyAiMessage(index),
              ),
              const SizedBox(width: 4),
              actionButton(
                key: 'chat-ai-report-$index',
                tooltip: 'Report a problem',
                icon: Icons.error_outline_rounded,
                onPressed: () => widget.onReportProblem(context),
              ),
              const SizedBox(width: 4),
              actionButton(
                key: 'chat-ai-speech-$index',
                tooltip: 'Read aloud',
                icon: Icons.volume_up_outlined,
              ),
            ],
          ),
          const Spacer(),
          actionButton(
            key: 'chat-ai-regenerate-$index',
            tooltip: 'Regenerate',
            icon: Icons.refresh_rounded,
          ),
        ],
      ),
    );
  }

  Future<void> _copyAiMessage(int index) async {
    if (index < 0 || index >= _messages.length) return;
    final message = _messages[index];
    if (message.role != 'ai' && message.role != 'model') return;

    final visibleText = stripInternalMessageTimestamps(
      message.text ?? '',
      knownTimestamp: message.timestamp,
    );
    try {
      await Clipboard.setData(
        ClipboardData(text: _markdownToPlainText(visibleText)),
      );
    } on PlatformException {
      if (mounted) {
        showAppToast(
          context,
          appText(context, 'Could not copy message', 'Pesan gagal disalin'),
        );
      }
      return;
    }

    if (!mounted) return;
    _copiedAiMessageTimers.remove(message.id)?.cancel();
    setState(() => _copiedAiMessageIds.add(message.id));
    showAppToast(context, appText(context, 'Message copied', 'Pesan disalin'));
    _copiedAiMessageTimers[message.id] = Timer(
      const Duration(milliseconds: 1400),
      () {
        _copiedAiMessageTimers.remove(message.id);
        if (mounted) setState(() => _copiedAiMessageIds.remove(message.id));
      },
    );
  }

  List<Widget> _buildLinkPreviews(String message) {
    final links = RegExp(r'https?://[^\s<>()]+')
        .allMatches(message)
        .map((match) => match.group(0)!)
        .map((value) => value.replaceFirst(RegExp(r'[.,!?;:]+$'), ''))
        .map(Uri.tryParse)
        .whereType<Uri>()
        .where((uri) => uri.hasAuthority && uri.host.isNotEmpty)
        .toSet();
    return links
        .map(
          (uri) => Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _ChatLinkPreviewCard(
              uri: uri,
              loader: widget.linkPreviewLoader ?? _loadChatLinkPreview,
            ),
          ),
        )
        .toList(growable: false);
  }

  Widget _buildVoiceNoteBubble(_VoiceNote voiceNote) {
    final isActive = _activeVoiceNoteId == voiceNote.id;
    final isPlaying = isActive && _isVoiceNotePlaying;
    final playbackPosition = isActive
        ? Duration(
            milliseconds: _voicePlaybackPosition.inMilliseconds
                .clamp(0, voiceNote.duration.inMilliseconds)
                .toInt(),
          )
        : Duration.zero;
    final playbackProgress = voiceNote.duration.inMilliseconds <= 0
        ? 0.0
        : playbackPosition.inMilliseconds / voiceNote.duration.inMilliseconds;
    final textColor = Theme.of(context).brightness == Brightness.dark
        ? Colors.white
        : Colors.white;
    return Semantics(
      container: true,
      label:
          'Voice message, ${_formatVoiceDuration(voiceNote.duration)}, ${_formatVoiceSize(voiceNote.sizeBytes)}',
      child: Row(
        key: ValueKey('voice-note-message-${voiceNote.id}'),
        children: [
          SizedBox(
            width: 40,
            height: 40,
            child: IconButton(
              key: ValueKey('voice-note-play-${voiceNote.id}'),
              onPressed: () => unawaited(_toggleVoiceNotePlayback(voiceNote)),
              tooltip: appText(
                context,
                isPlaying ? 'Pause voice message' : 'Play voice message',
                isPlaying ? 'Jeda pesan suara' : 'Putar pesan suara',
              ),
              padding: EdgeInsets.zero,
              style: IconButton.styleFrom(
                shape: const CircleBorder(),
                backgroundColor: const Color(0xFFA77BD0),
                side: const BorderSide(color: Color(0xFFA77BD0), width: 1.5),
                minimumSize: const Size(40, 40),
                maximumSize: const Size(40, 40),
              ),
              icon: CustomPaint(
                size: const Size(22, 22),
                painter: VoicePlaybackIconPainter(
                  isPlaying: isPlaying,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  key: ValueKey('voice-note-waveform-${voiceNote.id}'),
                  height: 27,
                  width: double.infinity,
                  child: LayoutBuilder(
                    builder: (context, constraints) => GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onLongPressStart: (details) => unawaited(
                        _startVoiceNoteScrubbing(
                          voiceNote,
                          details.localPosition.dx,
                          constraints.maxWidth,
                        ),
                      ),
                      onLongPressMoveUpdate: (details) => unawaited(
                        _seekVoiceNoteToPosition(
                          voiceNote,
                          details.localPosition.dx,
                          constraints.maxWidth,
                        ),
                      ),
                      child: CustomPaint(
                        painter: VoiceNoteWaveformPainter(
                          voiceNote.waveform,
                          playbackProgress,
                        ),
                        size: Size(constraints.maxWidth, 27),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Text(
                      isActive
                          ? '${_formatVoiceDuration(playbackPosition)} / ${_formatVoiceDuration(voiceNote.duration)}'
                          : _formatVoiceDuration(voiceNote.duration),
                      key: ValueKey('voice-note-duration-${voiceNote.id}'),
                      style: TextStyle(
                        color: textColor.withValues(alpha: 0.78),
                        fontSize: 10,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 5),
                    Container(
                      width: 4,
                      height: 4,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color(0xFFA77BD0),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      _formatVoiceSize(voiceNote.sizeBytes),
                      key: ValueKey('voice-note-size-${voiceNote.id}'),
                      style: TextStyle(
                        color: textColor.withValues(alpha: 0.62),
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpiredVoiceNoteBubble(_ChatMessage message) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: appText(
        context,
        'Expired voice message: ${message.text ?? ''}',
        'Pesan suara kedaluwarsa: ${message.text ?? ''}',
      ),
      child: Row(
        key: ValueKey('voice-note-expired-${message.id}'),
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: Color(0xFFA77BD0),
            ),
            child: const Icon(LucideIcons.play, color: Colors.white, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 27,
                  width: double.infinity,
                  child: Opacity(
                    opacity: 0.45,
                    child: CustomPaint(
                      painter: VoiceNoteWaveformPainter(
                        List<int>.generate(
                          36,
                          (index) => 7 + ((index * 13) % 17),
                        ),
                        0,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Container(
                      width: 25,
                      height: 5,
                      decoration: BoxDecoration(
                        color: colors.onSurfaceVariant.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const Spacer(),
                    Container(
                      width: 34,
                      height: 5,
                      decoration: BoxDecoration(
                        color: colors.onSurfaceVariant.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatVoiceDuration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  String _formatVoiceSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  void didChangeMetrics() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return;
    final keyboardHeight = views.first.viewInsets.bottom;
    if (_previousKeyboardHeight == 0 && keyboardHeight > 0) {
      _preserveMessageBottomOnKeyboardOpen =
          _messageScrollController.hasClients &&
          _messageScrollController.position.extentAfter <= 1;
      _syncMessageBottomPadding(
        preserveBottom: _preserveMessageBottomOnKeyboardOpen,
      );
    }
    if (_previousKeyboardHeight > 0 &&
        keyboardHeight == 0 &&
        _composerFocusNode.hasFocus) {
      _composerFocusNode.unfocus();
    }
    if (_previousKeyboardHeight > 0 && keyboardHeight == 0) {
      _preserveMessageBottomOnKeyboardOpen = false;
      _syncMessageBottomPadding();
    }
    _previousKeyboardHeight = keyboardHeight;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ownedGeminiChatService?.close();
    _attachmentMenuEntry?.remove();
    _attachmentMenuEntry?.dispose();
    _voiceRecordingTimer?.cancel();
    for (final timer in _copiedAiMessageTimers.values) {
      timer.cancel();
    }
    _cancelVoiceAmplitudeSubscription();
    unawaited(_voicePlayerStateSubscription?.cancel());
    unawaited(_voicePositionSubscription?.cancel());
    final recorder = _voiceNoteRecorder;
    final unfinishedRecordingPath = _voiceRecordingPath;
    if (recorder != null) {
      unawaited(
        _disposeRecorderAndDeleteRecording(recorder, unfinishedRecordingPath),
      );
    } else if (unfinishedRecordingPath != null) {
      unawaited(_tryDeleteTemporaryVoiceFile(unfinishedRecordingPath));
    }
    unawaited(_voiceNotePlayer.dispose());
    for (final message in _messages) {
      final path = message.voiceNote?.path;
      if (path != null) unawaited(_tryDeleteTemporaryVoiceFile(path));
    }
    _messageScrollController.dispose();
    _messageController.dispose();
    _composerMultiline.dispose();
    _composerHasMessage.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  Future<void> _disposeRecorder(VoiceNoteRecorder recorder) async {
    try {
      await recorder.cancel();
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription('while cancelling a recorder on disposal'),
        ),
      );
    }
    try {
      await recorder.dispose();
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription('while disposing the voice recorder'),
        ),
      );
    }
  }

  Future<void> _deleteTemporaryVoiceFile(String path) async {
    await (widget.voiceNoteFileStore ?? _TemporaryVoiceNoteFileStore()).delete(
      path,
    );
  }

  Future<void> _disposeRecorderAndDeleteRecording(
    VoiceNoteRecorder recorder,
    String? path,
  ) async {
    await _disposeRecorder(recorder);
    if (path != null) await _tryDeleteTemporaryVoiceFile(path);
  }

  Future<void> _tryDeleteTemporaryVoiceFile(String path) async {
    try {
      await _deleteTemporaryVoiceFile(path);
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription('while deleting a temporary voice note'),
        ),
      );
    }
  }

  void _toggleAttachmentMenu() {
    if (_attachmentMenuEntry != null) {
      _closeAttachmentMenu();
      return;
    }

    final entry = OverlayEntry(
      builder: (context) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey('attachment-menu-dismiss'),
              behavior: HitTestBehavior.opaque,
              onTap: _closeAttachmentMenu,
            ),
          ),
          CompositedTransformFollower(
            link: _attachmentMenuLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.topLeft,
            followerAnchor: Alignment.bottomLeft,
            offset: const Offset(-4, -10),
            child: Material(
              key: const ValueKey('attachment-menu'),
              color: Theme.of(context).colorScheme.surface,
              elevation: 8,
              shadowColor: Theme.of(context).shadowColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                width: 228,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _AttachmentMenuButton(
                      label: appText(context, 'Camera', 'Kamera'),
                      keyName: 'camera',
                      icon: LucideIcons.camera,
                      onTap: () => _selectAttachment('Camera'),
                    ),
                    _AttachmentMenuButton(
                      label: appText(context, 'Photo', 'Foto'),
                      keyName: 'photo',
                      icon: LucideIcons.image,
                      onTap: () => _selectAttachment('Photo'),
                    ),
                    _AttachmentMenuButton(
                      label: appText(context, 'File', 'File'),
                      keyName: 'file',
                      icon: LucideIcons.paperclip,
                      onTap: () => _selectAttachment('File'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    _attachmentMenuEntry = entry;
    Overlay.of(context).insert(entry);
  }

  void _closeAttachmentMenu() {
    final entry = _attachmentMenuEntry;
    if (entry == null) return;
    _attachmentMenuEntry = null;
    entry.remove();
    entry.dispose();
  }

  Future<void> _selectAttachment(String choice) async {
    _closeAttachmentMenu();
    if (!mounted) return;
    switch (choice) {
      case 'Camera':
        final photo = await openCameraCapture(context);
        if (!mounted || photo == null) return;
        setState(() {
          _selectedMedia.add(PickedMedia.fromFile(photo));
          _hasMessage = true;
        });
      case 'Photo':
        final selected = await showMediaGallery(context);
        if (!mounted || selected == null || selected.isEmpty) return;
        setState(() {
          _selectedMedia.addAll(selected);
          _hasMessage =
              _messageController.text.trim().isNotEmpty ||
              _selectedMedia.isNotEmpty;
        });
      case 'File':
        final selected = await openZArchiver(context);
        if (!mounted || selected == null || selected.isEmpty) return;
        setState(() {
          _selectedMedia.addAll(selected);
          _hasMessage =
              _messageController.text.trim().isNotEmpty ||
              _selectedMedia.isNotEmpty;
        });
    }
  }

  Widget _attachmentButton() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return CompositedTransformTarget(
      link: _attachmentMenuLink,
      child: SizedBox(
        width: 44,
        height: 44,
        child: IconButton(
          key: const ValueKey('composer-plus-button'),
          onPressed: _isAiBusy ? null : _toggleAttachmentMenu,
          tooltip: appText(context, 'Add attachment', 'Tambah lampiran'),
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          style: IconButton.styleFrom(
            shape: const CircleBorder(),
            side: BorderSide.none,
            minimumSize: const Size(44, 44),
            maximumSize: const Size(44, 44),
          ),
          icon: Icon(
            LucideIcons.plus,
            key: ValueKey('composer-plus-icon'),
            size: 27,
            color: isDark ? Colors.white : const Color(0xFF34363B),
          ),
        ),
      ),
    );
  }

  Widget _composerInput({required bool multiline}) {
    final colors = Theme.of(context).colorScheme;
    return KeyedSubtree(
      key: _composerInputKey,
      child: TextField(
        key: const ValueKey('composer-text-field'),
        controller: _messageController,
        focusNode: _composerFocusNode,
        readOnly: _isAiBusy,
        minLines: 1,
        maxLines: 4,
        textAlignVertical: multiline
            ? TextAlignVertical.top
            : TextAlignVertical.center,
        textCapitalization: TextCapitalization.sentences,
        style: TextStyle(color: colors.onSurface),
        decoration: InputDecoration(
          hintText: 'Message...',
          filled: false,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          constraints: multiline
              ? null
              : const BoxConstraints.tightFor(height: 44),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
        onChanged: _handleComposerChanged,
        onSubmitted: (_) {
          if (!_isAiBusy) _sendMessage();
        },
      ),
    );
  }

  Widget _composerActions() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isAiBusy = _isAiBusy;
    return ValueListenableBuilder<bool>(
      valueListenable: _composerHasMessage,
      builder: (context, hasMessage, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ventUnwindButton(),
          SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: hasMessage
                  ? isAiBusy
                        ? const SizedBox(
                            key: ValueKey('composer-ai-response-spinner'),
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : IconButton(
                            key: const ValueKey('composer-send-button'),
                            onPressed: isAiBusy ? null : _sendMessage,
                            tooltip: appText(
                              context,
                              'Send message',
                              'Kirim pesan',
                            ),
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              key: ValueKey('composer-send-icon'),
                              LucideIcons.send,
                              size: 24,
                              color: isDark
                                  ? Colors.white
                                  : const Color(0xFF34363B),
                            ),
                          )
                  : IconButton(
                      key: const ValueKey('composer-mic-button'),
                      onPressed: isAiBusy ? null : _startVoiceRecording,
                      tooltip: appText(
                        context,
                        'Use microphone',
                        'Gunakan mikrofon',
                      ),
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        LucideIcons.mic,
                        size: 24,
                        color: isAiBusy
                            ? (isDark
                                  ? Colors.white38
                                  : const Color(0xFF34363B)
                                        .withValues(alpha: 0.38))
                            : (isDark ? Colors.white : const Color(0xFF34363B)),
                      ),
                    ),
            ),
          ),
          if (!hasMessage)
            SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: isAiBusy
                    ? const SizedBox(
                        key: ValueKey('composer-ai-response-spinner'),
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      )
                    : IconButton(
                        key: const ValueKey('composer-visualize-button'),
                        onPressed: () {},
                        tooltip: appText(
                          context,
                          'Visualize',
                          'Visualisasikan',
                        ),
                        padding: EdgeInsets.zero,
                        style: IconButton.styleFrom(
                          backgroundColor: isDark
                              ? Colors.white
                              : const Color(0xFF17181B),
                          foregroundColor: isDark ? Colors.black : Colors.white,
                          shape: const CircleBorder(),
                          side: isDark
                              ? const BorderSide(color: Colors.white)
                              : BorderSide.none,
                          fixedSize: const Size(44, 44),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: Icon(
                          LucideIcons.audioLines,
                          key: const ValueKey('composer-visualize-icon'),
                          size: 23,
                          color: isDark ? Colors.black : Colors.white,
                        ),
                      ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _ventUnwindButton() {
    final colors = Theme.of(context).colorScheme;
    final isUnwindMode = _isUnwindMode;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: OutlinedButton.icon(
        key: const ValueKey('composer-vent-unwind-button'),
        onPressed: () => setState(() => _isUnwindMode = !_isUnwindMode),
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.onSurface,
          side: BorderSide(color: colors.outlineVariant),
          shape: const StadiumBorder(),
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
        ),
        icon: Icon(
          isUnwindMode ? LucideIcons.volume2 : LucideIcons.volumeX,
          size: 17,
        ),
        label: Text(isUnwindMode ? 'Unwind' : 'Vent'),
      ),
    );
  }

  Widget _composerContent({required bool keyboardVisible}) {
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _syncMessageBottomPadding(
          preserveBottom: _preserveMessageBottomOnKeyboardOpen,
        );
        return false;
      },
      child: SizeChangedLayoutNotifier(
        child: LayoutBuilder(
          key: _composerContentKey,
          builder: (context, constraints) {
            _composerAvailableWidth = constraints.maxWidth;
            if (_isStartingVoiceRecording || _isRecordingVoiceNote) {
              return _voiceRecordingControls();
            }
            return ValueListenableBuilder<bool>(
              valueListenable: _composerMultiline,
              builder: (context, isMultiline, _) {
                final stacked = keyboardVisible || isMultiline;
                final controls = stacked
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: _composerInput(multiline: isMultiline),
                          ),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              _attachmentButton(),
                              const Spacer(),
                              _composerActions(),
                            ],
                          ),
                        ],
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          _attachmentButton(),
                          Expanded(
                            child: SizedBox(
                              height: 44,
                              child: Center(
                                child: _composerInput(multiline: false),
                              ),
                            ),
                          ),
                          _composerActions(),
                        ],
                      );
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_selectedMedia.isNotEmpty) _selectedMediaStrip(),
                    controls,
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _voiceRecordingControls() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final elapsed = _voiceRecordingElapsed;
    final minutes = elapsed.inMinutes;
    final seconds = elapsed.inSeconds % 60;
    final tenth = (elapsed.inMilliseconds % 1000) ~/ 100;
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_isStartingVoiceRecording)
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: isDark
                            ? Colors.white70
                            : const Color(0xFF596879),
                      ),
                    )
                  else
                    AnimatedOpacity(
                      key: const ValueKey('voice-recording-indicator'),
                      opacity: _recordingPulseOn ? 1 : 0.35,
                      duration: const Duration(milliseconds: 100),
                      child: Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFFE5484D),
                            width: 2,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: const DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color(0xFFE5484D),
                            shape: BoxShape.circle,
                          ),
                          child: SizedBox(width: 5, height: 5),
                        ),
                      ),
                    ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      _isStartingVoiceRecording
                          ? appText(context, 'Preparing...', 'Menyiapkan...')
                          : '$minutes:${seconds.toString().padLeft(2, '0')},$tenth',
                      key: const ValueKey('voice-recording-timer'),
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      style: TextStyle(
                        color: isDark
                            ? Colors.white70
                            : const Color(0xFF596879),
                        fontSize: 13,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          TextButton(
            key: const ValueKey('voice-recording-cancel-button'),
            onPressed: () => unawaited(_finishVoiceRecording(cancel: true)),
            style: TextButton.styleFrom(
              foregroundColor: isDark
                  ? Colors.white70
                  : const Color(0xFF596879),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              minimumSize: const Size(64, 40),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(appText(context, 'Cancel', 'Batal')),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: IconButton(
                      key: const ValueKey('voice-recording-send-button'),
                      onPressed: _isStartingVoiceRecording
                          ? null
                          : () =>
                                unawaited(_finishVoiceRecording(cancel: false)),
                      tooltip: appText(
                        context,
                        'Send voice message',
                        'Kirim pesan suara',
                      ),
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        backgroundColor: isDark
                            ? Colors.white
                            : const Color(0xFF17181B),
                        foregroundColor: isDark ? Colors.black : Colors.white,
                        shape: const CircleBorder(),
                        side: isDark
                            ? const BorderSide(color: Colors.white)
                            : BorderSide.none,
                        fixedSize: const Size(44, 44),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(LucideIcons.send, size: 21),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _selectedMediaStrip() {
    return SizedBox(
      key: const ValueKey('composer-selected-media'),
      height: 104,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        scrollDirection: Axis.horizontal,
        itemCount: _selectedMedia.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, index) {
          final media = _selectedMedia[index];
          return Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              GestureDetector(
                key: ValueKey('composer-preview-media-$index'),
                onTap: media.isPreviewable
                    ? () => Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => MediaPreviewScreen(media: [media]),
                        ),
                      )
                    : null,
                child: buildMediaThumbnail(context, media, size: 88),
              ),
              if (media.isVideo && media.allowPreview)
                const Positioned(
                  left: 35,
                  top: 35,
                  child: Icon(
                    Icons.play_circle_fill,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
              Positioned(
                right: 3,
                top: 3,
                child: Material(
                  color: const Color(0xD945474D),
                  shape: const CircleBorder(),
                  child: InkWell(
                    key: ValueKey('composer-remove-media-$index'),
                    customBorder: const CircleBorder(),
                    onTap: () => setState(() {
                      _selectedMedia.removeAt(index);
                      _hasMessage =
                          _messageController.text.trim().isNotEmpty ||
                          _selectedMedia.isNotEmpty;
                    }),
                    child: const SizedBox(
                      width: 27,
                      height: 27,
                      child: Icon(
                        CupertinoIcons.xmark,
                        color: Colors.white,
                        size: 13,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _startVoiceRecording() async {
    if (_isAiBusy ||
        _isStartingVoiceRecording ||
        _isRecordingVoiceNote ||
        _isFinishingVoiceNote) {
      return;
    }

    final recorder =
        widget.voiceNoteRecorderFactory?.call() ?? _PluginVoiceNoteRecorder();
    _voiceNoteRecorder = recorder;
    _voiceRecordingCancelled = false;
    final permissionDeniedMessage = appText(
      context,
      'Microphone permission was denied. Allow microphone access in Settings, then try again.',
      'Izin mikrofon ditolak. Izinkan akses mikrofon di Pengaturan, lalu coba lagi.',
    );
    setState(() {
      _isStartingVoiceRecording = true;
      _voiceRecordingElapsed = Duration.zero;
      _recordingPulseOn = true;
    });
    _composerFocusNode.unfocus();

    try {
      if (!await recorder.hasPermission()) {
        throw _VoiceNotePermissionException(permissionDeniedMessage);
      }
      if (_voiceRecordingCancelled || !mounted) {
        await recorder.cancel();
        await recorder.dispose();
        if (identical(_voiceNoteRecorder, recorder)) _voiceNoteRecorder = null;
        return;
      }

      final directory =
          await (widget.voiceNoteTemporaryDirectoryProvider?.call() ??
              getTemporaryDirectory());
      final path =
          '${directory.path}/cheya-voice-note-${DateTime.now().microsecondsSinceEpoch}.m4a';
      _voiceRecordingPath = path;
      await recorder.start(path);
      if (_voiceRecordingCancelled || !mounted) {
        await recorder.cancel();
        await recorder.dispose();
        _voiceNoteRecorder = null;
        _voiceRecordingPath = null;
        return;
      }

      _voiceRecordingAmplitudes.clear();
      _voiceRecordingStopwatch
        ..reset()
        ..start();
      _voiceAmplitudeSubscription = recorder.amplitudeStream().listen(
        _voiceRecordingAmplitudes.add,
        onError: (Object error, StackTrace stackTrace) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stackTrace,
              library: 'CheyaVerse voice notes',
              context: ErrorDescription(
                'while reading voice recording amplitudes',
              ),
            ),
          );
        },
      );
      _voiceRecordingTimer?.cancel();
      _voiceRecordingTimer = Timer.periodic(const Duration(milliseconds: 100), (
        _,
      ) {
        if (!mounted) return;
        setState(() {
          _voiceRecordingElapsed = _voiceRecordingStopwatch.elapsed;
          _recordingPulseOn =
              _voiceRecordingElapsed.inMilliseconds % 1000 < 500;
        });
      });
      setState(() {
        _isStartingVoiceRecording = false;
        _isRecordingVoiceNote = true;
      });
    } catch (error, stackTrace) {
      _voiceRecordingStopwatch.stop();
      _voiceRecordingTimer?.cancel();
      _voiceRecordingTimer = null;
      _cancelVoiceAmplitudeSubscription();
      try {
        await recorder.cancel();
      } catch (cleanupError, cleanupStackTrace) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: cleanupError,
            stack: cleanupStackTrace,
            library: 'CheyaVerse voice notes',
            context: ErrorDescription(
              'while cleaning up a failed voice recording start',
            ),
          ),
        );
      }
      try {
        await recorder.dispose();
      } catch (cleanupError, cleanupStackTrace) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: cleanupError,
            stack: cleanupStackTrace,
            library: 'CheyaVerse voice notes',
            context: ErrorDescription(
              'while disposing a failed voice recorder',
            ),
          ),
        );
      }
      final path = _voiceRecordingPath;
      _voiceRecordingPath = null;
      if (path != null) {
        try {
          await _deleteTemporaryVoiceFile(path);
        } catch (cleanupError, cleanupStackTrace) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: cleanupError,
              stack: cleanupStackTrace,
              library: 'CheyaVerse voice notes',
              context: ErrorDescription(
                'while deleting a failed voice recording',
              ),
            ),
          );
        }
      }
      if (identical(_voiceNoteRecorder, recorder)) _voiceNoteRecorder = null;
      if (mounted && !_voiceRecordingCancelled) {
        setState(() {
          _isStartingVoiceRecording = false;
          _isRecordingVoiceNote = false;
        });
        final message = error is _VoiceNotePermissionException
            ? error.message
            : appText(
                context,
                'Could not start voice recording: $error',
                'Tidak dapat memulai rekaman suara: $error',
              );
        _showVoiceNoteError(message.toString());
      }
      if (!_voiceRecordingCancelled &&
          error is! _VoiceNotePermissionException) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stackTrace,
            library: 'CheyaVerse voice notes',
            context: ErrorDescription('while starting a voice recording'),
          ),
        );
      }
    }
  }

  Future<void> _finishVoiceRecording({required bool cancel}) async {
    if (_isFinishingVoiceNote) return;
    if (_isStartingVoiceRecording) {
      if (cancel) {
        _voiceRecordingCancelled = true;
        setState(() => _isStartingVoiceRecording = false);
      }
      return;
    }
    final recorder = _voiceNoteRecorder;
    if (recorder == null) return;

    _isFinishingVoiceNote = true;
    _voiceRecordingTimer?.cancel();
    _voiceRecordingTimer = null;
    _voiceRecordingStopwatch.stop();
    final duration = _voiceRecordingStopwatch.elapsed;
    final amplitudes = List<double>.of(_voiceRecordingAmplitudes);
    String? recordingPath;
    Object? finishError;
    StackTrace? finishStackTrace;
    try {
      if (cancel) {
        await recorder.cancel();
      } else {
        recordingPath = await recorder.stop();
      }
    } catch (error, stackTrace) {
      finishError = error;
      finishStackTrace = stackTrace;
    }
    _cancelVoiceAmplitudeSubscription();
    try {
      await recorder.dispose();
    } catch (error, stackTrace) {
      finishError ??= error;
      finishStackTrace ??= stackTrace;
    }

    final path = recordingPath ?? _voiceRecordingPath;
    _voiceNoteRecorder = null;
    _voiceRecordingPath = null;
    _voiceRecordingAmplitudes.clear();
    _voiceRecordingCancelled = cancel;
    if (mounted) {
      setState(() {
        _isStartingVoiceRecording = false;
        _isRecordingVoiceNote = false;
        _voiceRecordingElapsed = Duration.zero;
      });
    }
    _isFinishingVoiceNote = false;

    if (!mounted) {
      if (path != null) await _tryDeleteTemporaryVoiceFile(path);
      return;
    }
    if (cancel) {
      if (path != null) {
        try {
          await _deleteTemporaryVoiceFile(path);
        } catch (error, stackTrace) {
          _showVoiceNoteError('Could not discard the voice recording: $error');
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stackTrace,
              library: 'CheyaVerse voice notes',
              context: ErrorDescription(
                'while discarding a cancelled voice recording',
              ),
            ),
          );
        }
      }
      if (finishError != null) {
        _showVoiceNoteError('Could not cancel voice recording: $finishError');
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: finishError,
            stack: finishStackTrace,
            library: 'CheyaVerse voice notes',
            context: ErrorDescription('while cancelling a voice recording'),
          ),
        );
      }
      return;
    }
    if (finishError != null) {
      if (path != null) await _tryDeleteTemporaryVoiceFile(path);
      _showVoiceNoteError('Could not finish voice recording: $finishError');
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: finishError,
          stack: finishStackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription('while finishing a voice recording'),
        ),
      );
      return;
    }
    if (path == null) {
      _showVoiceNoteError(
        appText(
          context,
          'The voice recording did not produce an audio file.',
          'Rekaman suara tidak menghasilkan file audio.',
        ),
      );
      return;
    }

    final fileStore =
        widget.voiceNoteFileStore ?? _TemporaryVoiceNoteFileStore();
    late final bool fileExists;
    late final int sizeBytes;
    try {
      fileExists = await fileStore.exists(path);
      if (!mounted) {
        await _tryDeleteTemporaryVoiceFile(path);
        return;
      }
      if (!fileExists) {
        _showVoiceNoteError(
          appText(
            context,
            'The voice recording file could not be found.',
            'File rekaman suara tidak ditemukan.',
          ),
        );
        return;
      }
      sizeBytes = await fileStore.length(path);
    } catch (error, stackTrace) {
      await _tryDeleteTemporaryVoiceFile(path);
      if (mounted) {
        _showVoiceNoteError('Could not read the voice recording file: $error');
      }
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription('while reading a voice recording file'),
        ),
      );
      return;
    }
    if (!mounted) {
      await _tryDeleteTemporaryVoiceFile(path);
      return;
    }
    if (sizeBytes == 0) {
      await _tryDeleteTemporaryVoiceFile(path);
      if (!mounted) return;
      _showVoiceNoteError(
        appText(
          context,
          'The voice recording is empty. Record again and try sending it.',
          'Rekaman suara kosong. Rekam ulang sebelum mengirim.',
        ),
      );
      return;
    }

    final voiceNote = _VoiceNote(
      id: 'voice-${DateTime.now().microsecondsSinceEpoch}',
      path: path,
      duration: duration,
      sizeBytes: sizeBytes,
      waveform: _voiceWaveform(amplitudes),
    );
    if (!mounted) {
      await _tryDeleteTemporaryVoiceFile(path);
      return;
    }
    final now = DateTime.now();
    final message = _ChatMessage.voice(
      id: createUuidV4(),
      note: voiceNote,
      timestamp: formatIndonesianTimestamp(now),
      createdAtUtc: now.toUtc().microsecondsSinceEpoch,
    );
    setState(() => _messages.add(message));
    _scrollMessagesToBottom();
    _enqueueVoiceNoteSend(message.id);
  }

  void _enqueueVoiceNoteSend(String messageId) {
    final isId = isIndonesian(context);
    String localize(String english, String indonesian) =>
        isId ? indonesian : english;
    _textSendQueue = _textSendQueue
        .then((_) => _attemptVoiceNoteSend(messageId))
        .catchError((Object error, StackTrace stackTrace) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stackTrace,
              library: 'CheyaVerse voice notes',
              context: ErrorDescription(
                'while processing a queued voice-note message',
              ),
            ),
          );
          if (!mounted) return;
          _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
          _addChatNotification(
            messageId: messageId,
            message:
                '${localize('Could not process this voice note', 'Pesan suara ini gagal diproses')}: $error',
          );
        });
  }

  Future<void> _attemptVoiceNoteSend(String messageId) async {
    if (!mounted) return;
    final isId = isIndonesian(context);
    String localize(String english, String indonesian) =>
        isId ? indonesian : english;
    final messageIndex = _messages.indexWhere(
      (message) => message.id == messageId && message.isVoiceNote,
    );
    if (messageIndex < 0) return;
    final message = _messages[messageIndex];
    final voiceNote = message.voiceNote;
    if (voiceNote == null) {
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message: localize(
          'This voice note is no longer available to send.',
          'Pesan suara ini sudah tidak tersedia untuk dikirim.',
        ),
      );
      return;
    }
    _removeNotificationsForMessage(messageId);
    _updateTextMessage(messageId, _ChatMessageStatus.waitingForAi);

    late final List<String> apiKeys;
    try {
      apiKeys = await _readAvailableGeminiApiKeys();
    } catch (error) {
      if (!mounted) return;
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('Could not read Gemini API keys', 'API key Gemini gagal dibaca')}: $error',
      );
      return;
    }
    if (!mounted) return;
    if (apiKeys.isEmpty) {
      final configuredApiKeys = await _readGeminiApiKeys();
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message: configuredApiKeys.isEmpty
            ? localize(
                'Add a Gemini API key in Settings > Configure, then retry.',
                'Tambahkan API key Gemini di Pengaturan > Konfigurasi, lalu coba lagi.',
              )
            : localize(
                'All configured Gemini API keys previously failed. Update an API key in Settings > Configure, then retry.',
                'Semua API key Gemini yang tersimpan sebelumnya gagal. Perbarui API key di Pengaturan > Konfigurasi, lalu coba lagi.',
              ),
      );
      return;
    }

    for (final staleMessageId in _messagesNeedingCleanup.toList()) {
      _messagesNeedingCleanup.remove(staleMessageId);
      try {
        await _chatMessageStore.deleteMessage(staleMessageId);
      } catch (error) {
        _messagesNeedingCleanup.add(staleMessageId);
        _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
        _addChatNotification(
          messageId: messageId,
          message:
              '${localize('Could not clean up failed local messages before retrying', 'Pesan lokal yang gagal tidak bisa dibersihkan sebelum dicoba ulang')}: $error',
        );
        return;
      }
    }

    late final List<int> audioBytes;
    try {
      audioBytes =
          await (widget.voiceNoteFileStore ?? _TemporaryVoiceNoteFileStore())
              .readBytes(voiceNote.path);
      if (audioBytes.isEmpty) {
        throw const GeminiApiException('The voice recording is empty.');
      }
    } catch (error) {
      if (!mounted) return;
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('Could not read the voice recording', 'File rekaman suara gagal dibaca')}: $error',
      );
      return;
    }

    late final List<ChatMessageRecord> conversation;
    try {
      conversation = await _chatMessageStore.getMessages();
    } catch (error) {
      if (!mounted) return;
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('Could not load chat history', 'Riwayat chat gagal dimuat')}: $error',
      );
      return;
    }

    try {
      await _chatMessageStore.insertUserMessage(message.toRecord());
    } catch (error) {
      if (!mounted) return;
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('Could not save your voice note locally', 'Pesan suara gagal disimpan di perangkat')}: $error',
      );
      return;
    }

    final playSendSound = widget.onSendSound;
    if (playSendSound != null) unawaited(playSendSound());

    late final GeminiVoiceNoteResponse response;
    try {
      response = await _withApiKeyFallback(
        apiKeys,
        (apiKey) => _geminiChatService.generateVoiceNoteReply(
          apiKey: apiKey,
          conversation: conversation,
          audioBytes: audioBytes,
          mimeType: 'audio/mp4',
          userName: widget.appPreferences?.displayName ?? '',
          communicationStyle: widget.appPreferences?.communicationStyle ?? '',
          responsePreferences: widget.appPreferences?.responsePreferences ?? '',
          personalContext: widget.appPreferences?.personalContext ?? '',
        ),
      );
    } catch (error) {
      if (!mounted) return;
      var failure = error.toString();
      try {
        await _chatMessageStore.deleteMessage(messageId);
      } catch (cleanupError) {
        _messagesNeedingCleanup.add(messageId);
        failure =
            '$failure ${localize('The failed voice note could not be removed from local storage', 'Pesan suara yang gagal tidak bisa dihapus dari penyimpanan lokal')}: $cleanupError';
      }
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('Gemini could not process the voice note', 'Gemini gagal memproses pesan suara')}: $failure',
      );
      return;
    }
    if (!mounted) return;

    final userMessage = message.withText(response.transcript);
    final aiRecord = _newTextRecord(
      'ai',
      stripInternalMessageTimestamps(response.reply),
    );
    final aiMessage = _ChatMessage.fromRecord(aiRecord);
    final currentIndex = _messages.indexWhere((entry) => entry.id == messageId);
    if (currentIndex < 0) return;
    setState(() {
      _messages[currentIndex] = userMessage
          .withResponseId(aiRecord.id)
          .withStatus(_ChatMessageStatus.savingExchange);
      _messages.add(aiMessage.withStatus(_ChatMessageStatus.savingExchange));
    });
    final playReceiveSound = widget.onReceiveSound;
    if (playReceiveSound != null) unawaited(playReceiveSound());
    _scrollMessagesToBottom();

    try {
      await _chatMessageStore.saveExchange(userMessage.toRecord(), aiRecord);
    } catch (error) {
      var failure = error.toString();
      try {
        await _chatMessageStore.deleteMessage(messageId);
      } catch (cleanupError) {
        _messagesNeedingCleanup.add(messageId);
        failure =
            '$failure ${localize('The unsaved voice note could not be removed from local storage', 'Pesan suara yang belum tersimpan tidak bisa dihapus dari penyimpanan lokal')}: $cleanupError';
      }
      _updateExchangeStatuses(
        messageId,
        aiRecord.id,
        _ChatMessageStatus.failedSave,
      );
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('The voice-note exchange is cached, but could not be saved', 'Pesan suara dan balasan tersimpan sementara, tetapi gagal disimpan')}: $failure',
      );
      return;
    }

    _updateExchangeStatuses(messageId, aiRecord.id, _ChatMessageStatus.sent);
    _removeNotificationsForMessage(messageId);
  }

  List<int> _voiceWaveform(List<double> amplitudes) {
    const barCount = 36;
    if (amplitudes.isEmpty) return List<int>.filled(barCount, 7);
    return List<int>.generate(barCount, (index) {
      final start = (index * amplitudes.length / barCount).floor();
      final end = math.max(
        start + 1,
        ((index + 1) * amplitudes.length / barCount).ceil(),
      );
      var peak = -60.0;
      for (var sampleIndex = start; sampleIndex < end; sampleIndex++) {
        if (sampleIndex < amplitudes.length) {
          peak = math.max(peak, amplitudes[sampleIndex]);
        }
      }
      final normalized = ((peak + 55) / 55).clamp(0.0, 1.0);
      return 5 + (normalized * 23).round();
    });
  }

  void _scrollMessagesToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_messageScrollController.hasClients) return;
      _messageScrollController.animateTo(
        _messageScrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  void _keepStreamingReplyVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_messageScrollController.hasClients) return;
      final position = _messageScrollController.position;
      if (position.extentAfter <= 48) {
        position.jumpTo(position.maxScrollExtent);
      }
    });
  }

  void _showVoiceNoteError(String message) {
    if (!mounted) return;
    showAppToast(context, message);
  }

  void _cancelVoiceAmplitudeSubscription() {
    final subscription = _voiceAmplitudeSubscription;
    _voiceAmplitudeSubscription = null;
    if (subscription == null) return;
    unawaited(
      subscription.cancel().catchError((Object error, StackTrace stackTrace) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stackTrace,
            library: 'CheyaVerse voice notes',
            context: ErrorDescription(
              'while cancelling the recording amplitude stream',
            ),
          ),
        );
      }),
    );
  }

  Future<void> _toggleVoiceNotePlayback(_VoiceNote voiceNote) async {
    try {
      if (_activeVoiceNoteId == voiceNote.id) {
        if (_isVoiceNotePlaying) {
          await _voiceNotePlayer.pause();
        } else if (_voiceNotePlayer.state == PlayerState.paused) {
          await _voiceNotePlayer.resume();
        } else {
          await _voiceNotePlayer.play(voiceNote.path);
        }
      } else {
        await _voiceNotePlayer.stop();
        if (!mounted) return;
        setState(() {
          _activeVoiceNoteId = voiceNote.id;
          _voicePlaybackPosition = Duration.zero;
          _isPreparingVoiceNoteScrub = false;
          _pendingVoiceSeekPosition = null;
        });
        await _voiceNotePlayer.play(voiceNote.path);
      }
    } catch (error, stackTrace) {
      if (mounted) {
        _showVoiceNoteError('Could not play voice message: $error');
      }
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription('while playing a voice message'),
        ),
      );
    }
  }

  Future<void> _playNextContiguousVoiceNote() async {
    final activeId = _activeVoiceNoteId;
    if (activeId == null) return;
    final activeIndex = _messages.indexWhere(
      (message) => message.voiceNote?.id == activeId,
    );
    final nextIndex = activeIndex + 1;
    final nextVoiceNote = activeIndex < 0 || nextIndex >= _messages.length
        ? null
        : _messages[nextIndex].voiceNote;
    if (nextVoiceNote == null) {
      setState(() {
        _isVoiceNotePlaying = false;
        _activeVoiceNoteId = null;
        _voicePlaybackPosition = Duration.zero;
      });
      return;
    }

    setState(() {
      _activeVoiceNoteId = nextVoiceNote.id;
      _voicePlaybackPosition = Duration.zero;
      _isVoiceNotePlaying = true;
      _pendingVoiceSeekPosition = null;
    });
    try {
      await _voiceNotePlayer.play(nextVoiceNote.path);
    } catch (error, stackTrace) {
      if (mounted) {
        _showVoiceNoteError('Could not play voice message: $error');
      }
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription(
            'while continuing to the next voice message',
          ),
        ),
      );
    }
  }

  Future<void> _startVoiceNoteScrubbing(
    _VoiceNote voiceNote,
    double localX,
    double waveformWidth,
  ) async {
    final targetPosition = _voicePositionForWaveform(
      voiceNote,
      localX,
      waveformWidth,
    );
    try {
      if (_activeVoiceNoteId != voiceNote.id) {
        if (!mounted) return;
        setState(() {
          _activeVoiceNoteId = voiceNote.id;
          _voicePlaybackPosition = targetPosition;
          _isPreparingVoiceNoteScrub = true;
          _pendingVoiceSeekPosition = null;
        });
        await _voiceNotePlayer.stop();
        await _voiceNotePlayer.play(voiceNote.path);
        if (!mounted || _activeVoiceNoteId != voiceNote.id) return;
        setState(() => _isPreparingVoiceNoteScrub = false);
        await _seekVoiceNoteToPosition(
          voiceNote,
          voiceNote.duration.inMilliseconds <= 0
              ? 0
              : _voicePlaybackPosition.inMilliseconds /
                    voiceNote.duration.inMilliseconds *
                    waveformWidth,
          waveformWidth,
        );
        return;
      }
      await _seekVoiceNoteToPosition(voiceNote, localX, waveformWidth);
    } catch (error, stackTrace) {
      if (mounted) {
        if (_activeVoiceNoteId == voiceNote.id) {
          setState(() => _isPreparingVoiceNoteScrub = false);
        }
        _showVoiceNoteError('Could not seek voice message: $error');
      }
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription('while seeking a voice message'),
        ),
      );
    }
  }

  Future<void> _seekVoiceNoteToPosition(
    _VoiceNote voiceNote,
    double localX,
    double waveformWidth,
  ) async {
    if (_activeVoiceNoteId != voiceNote.id || waveformWidth <= 0) return;
    final position = _voicePositionForWaveform(
      voiceNote,
      localX,
      waveformWidth,
    );
    if (mounted && _activeVoiceNoteId == voiceNote.id) {
      setState(() => _voicePlaybackPosition = position);
    }
    if (_isPreparingVoiceNoteScrub) {
      return;
    }
    _pendingVoiceSeekPosition = position;
    if (_isVoiceNoteSeeking) return;
    _isVoiceNoteSeeking = true;
    try {
      while (_pendingVoiceSeekPosition != null &&
          _activeVoiceNoteId == voiceNote.id) {
        final nextPosition = _pendingVoiceSeekPosition!;
        _pendingVoiceSeekPosition = null;
        await _voiceNotePlayer.seek(nextPosition);
      }
    } catch (error, stackTrace) {
      if (mounted) {
        _showVoiceNoteError('Could not seek voice message: $error');
      }
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'CheyaVerse voice notes',
          context: ErrorDescription('while seeking a voice message'),
        ),
      );
    } finally {
      _isVoiceNoteSeeking = false;
    }
  }

  Duration _voicePositionForWaveform(
    _VoiceNote voiceNote,
    double localX,
    double waveformWidth,
  ) {
    if (waveformWidth <= 0 || voiceNote.duration.inMilliseconds <= 0) {
      return Duration.zero;
    }
    final progress = (localX / waveformWidth).clamp(0.0, 1.0);
    return Duration(
      milliseconds: (voiceNote.duration.inMilliseconds * progress).round(),
    );
  }

  void _sendMessage() {
    if (_isAiBusy) return;
    final message = _messageController.text.trim();
    if (message.isEmpty && _selectedMedia.isEmpty) return;
    if (_selectedMedia.isNotEmpty) {
      setState(() {
        final attachmentLabel = appText(
          context,
          '${_selectedMedia.length} attachment(s)',
          '${_selectedMedia.length} lampiran',
        );
        _messages.add(
          _ChatMessage.text(
            id: createUuidV4(),
            role: 'user',
            text: [if (message.isNotEmpty) message, attachmentLabel].join('\n'),
            timestamp: '',
            createdAtUtc: 0,
          ),
        );
        _messageController.clear();
        _composerMultiline.value = false;
        _selectedMedia.clear();
        _hasMessage = false;
      });
      _scrollMessagesToBottom();
      final playSendSound = widget.onSendSound;
      if (playSendSound != null) unawaited(playSendSound());
      return;
    }

    final userMessage = _newTextRecord('user', message);
    setState(() {
      _messages.add(
        _ChatMessage.fromRecord(userMessage)
            .withStatus(_ChatMessageStatus.savingUser),
      );
      _messageController.clear();
      _composerMultiline.value = false;
      _hasMessage = false;
    });
    _scrollMessagesToBottom();
    _enqueueTextMessageSend(userMessage.id);
  }

  void _enqueueTextMessageSend(String messageId) {
    final isId = isIndonesian(context);
    String localize(String english, String indonesian) =>
        isId ? indonesian : english;
    _textSendQueue = _textSendQueue
        .then((_) => _attemptTextMessageSend(messageId))
        .catchError((Object error, StackTrace stackTrace) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stackTrace,
              library: 'CheyaVerse chat',
              context: ErrorDescription(
                'while processing a queued text message',
              ),
            ),
          );
          if (!mounted) return;
          _addChatNotification(
            messageId: messageId,
            message:
                '${localize('Could not process this message', 'Pesan ini gagal diproses')}: $error',
          );
        });
  }

  Future<void> _attemptTextMessageSend(String messageId) async {
    if (!mounted) return;
    final isId = isIndonesian(context);
    String localize(String english, String indonesian) =>
        isId ? indonesian : english;
    final messageIndex = _messages.indexWhere(
      (message) => message.id == messageId && message.role == 'user',
    );
    if (messageIndex < 0) return;
    final message = _messages[messageIndex];
    _removeNotificationsForMessage(messageId);
    _updateTextMessage(messageId, _ChatMessageStatus.savingUser);

    late final List<String> apiKeys;
    try {
      apiKeys = await _readAvailableGeminiApiKeys();
    } catch (error) {
      if (!mounted) return;
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('Could not read Gemini API keys', 'API key Gemini gagal dibaca')}: $error',
      );
      return;
    }
    if (!mounted) return;
    if (apiKeys.isEmpty) {
      final configuredApiKeys = await _readGeminiApiKeys();
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message: configuredApiKeys.isEmpty
            ? localize(
                'Add a Gemini API key in Settings > Configure, then retry.',
                'Tambahkan API key Gemini di Pengaturan > Konfigurasi, lalu coba lagi.',
              )
            : localize(
                'All configured Gemini API keys previously failed. Update an API key in Settings > Configure, then retry.',
                'Semua API key Gemini yang tersimpan sebelumnya gagal. Perbarui API key di Pengaturan > Konfigurasi, lalu coba lagi.',
              ),
      );
      return;
    }

    for (final staleMessageId in _messagesNeedingCleanup.toList()) {
      _messagesNeedingCleanup.remove(staleMessageId);
      try {
        await _chatMessageStore.deleteMessage(staleMessageId);
      } catch (error) {
        _messagesNeedingCleanup.add(staleMessageId);
        _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
        _addChatNotification(
          messageId: messageId,
          message:
              '${localize('Could not clean up failed local messages before retrying', 'Pesan lokal yang gagal tidak bisa dibersihkan sebelum dicoba ulang')}: $error',
        );
        return;
      }
    }

    try {
      await _chatMessageStore.insertUserMessage(message.toRecord());
    } catch (error) {
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('Could not save your message locally', 'Pesan gagal disimpan di perangkat')}: $error',
      );
      return;
    }

    _updateTextMessage(messageId, _ChatMessageStatus.waitingForAi);

    late final ChatMessageRecord aiRecord;
    try {
      final conversation = await _chatMessageStore.getMessages();
      final playSendSound = widget.onSendSound;
      if (playSendSound != null) unawaited(playSendSound());
      aiRecord = await _generateStreamingReply(
        apiKeys: apiKeys,
        conversation: conversation,
      );
    } catch (error) {
      var failure = error.toString();
      try {
        await _chatMessageStore.deleteMessage(messageId);
      } catch (cleanupError) {
        _messagesNeedingCleanup.add(messageId);
        failure =
            '$failure ${localize('The failed message also could not be removed from local storage', 'Pesan yang gagal juga tidak bisa dihapus dari penyimpanan lokal')}: $cleanupError';
      }
      _updateTextMessage(messageId, _ChatMessageStatus.failedSend);
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('Gemini could not reply or save its streamed response', 'Gemini gagal membalas atau menyimpan balasan streaming')}: $failure',
      );
      return;
    }

    final currentIndex = _messages.indexWhere((entry) => entry.id == messageId);
    if (currentIndex < 0 || !mounted) return;
    final aiIndex = _messages.indexWhere((entry) => entry.id == aiRecord.id);
    setState(() {
      _messages[currentIndex] = _messages[currentIndex]
          .withResponseId(aiRecord.id)
          .withStatus(_ChatMessageStatus.savingExchange);
      if (aiIndex < 0) {
        _messages.add(
          _ChatMessage.fromRecord(aiRecord)
              .withStatus(_ChatMessageStatus.savingExchange),
        );
      } else {
        _messages[aiIndex] = _messages[aiIndex].withStatus(
          _ChatMessageStatus.savingExchange,
        );
      }
    });
    _scrollMessagesToBottom();

    try {
      await _chatMessageStore.saveExchange(message.toRecord(), aiRecord);
    } catch (error) {
      var failure = error.toString();
      try {
        await _chatMessageStore.deleteMessage(messageId);
      } catch (cleanupError) {
        _messagesNeedingCleanup.add(messageId);
        failure =
            '$failure ${localize('The unsaved user message could not be removed', 'Pesan pengguna yang belum tersimpan tidak bisa dihapus')}: $cleanupError';
      }
      try {
        await _chatMessageStore.deleteMessage(aiRecord.id);
      } catch (cleanupError) {
        _messagesNeedingCleanup.add(aiRecord.id);
        failure =
            '$failure ${localize('The streamed AI reply also could not be removed from local storage', 'Balasan AI streaming juga tidak bisa dihapus dari penyimpanan lokal')}: $cleanupError';
      }
      _updateExchangeStatuses(
        messageId,
        aiRecord.id,
        _ChatMessageStatus.failedSave,
      );
      _addChatNotification(
        messageId: messageId,
        message:
            '${localize('The AI reply is cached, but the exchange could not be saved', 'Balasan AI tersimpan sementara, tetapi percakapan gagal disimpan')}: $failure',
      );
      return;
    }

    _updateExchangeStatuses(messageId, aiRecord.id, _ChatMessageStatus.sent);
    _removeNotificationsForMessage(messageId);
  }

  void _retryTextMessage(String messageId) {
    if (_isAiBusy) return;
    final userMessage = _messages.where(
      (message) => message.id == messageId && message.role == 'user',
    );
    if (userMessage.isEmpty) return;
    final message = userMessage.first;
    if (message.status == _ChatMessageStatus.failedSave) {
      _enqueueExchangeSaveRetry(message);
      return;
    }
    if (message.status == _ChatMessageStatus.failedSend) {
      if (message.isVoiceNote) {
        _enqueueVoiceNoteSend(messageId);
      } else {
        _enqueueTextMessageSend(messageId);
      }
    }
  }

  void _enqueueExchangeSaveRetry(_ChatMessage userMessage) {
    final responseId = userMessage.responseId;
    if (responseId == null) {
      _addChatNotification(
        messageId: userMessage.id,
        message: appText(
          context,
          'The cached AI reply is unavailable. Send the message again.',
          'Balasan AI sementara tidak tersedia. Kirim ulang pesan ini.',
        ),
      );
      return;
    }
    final aiMessages = _messages.where((message) => message.id == responseId);
    if (aiMessages.isEmpty) {
      _addChatNotification(
        messageId: userMessage.id,
        message: appText(
          context,
          'The cached AI reply is unavailable. Send the message again.',
          'Balasan AI sementara tidak tersedia. Kirim ulang pesan ini.',
        ),
      );
      return;
    }
    final aiMessage = aiMessages.first;
    final isId = isIndonesian(context);
    String localize(String english, String indonesian) =>
        isId ? indonesian : english;
    _textSendQueue = _textSendQueue
        .then((_) async {
          _removeNotificationsForMessage(userMessage.id);
          _updateExchangeStatuses(
            userMessage.id,
            aiMessage.id,
            _ChatMessageStatus.savingExchange,
          );
          try {
            await _chatMessageStore.saveExchange(
              userMessage.toRecord(),
              aiMessage.toRecord(),
            );
          } catch (error) {
            _updateExchangeStatuses(
              userMessage.id,
              aiMessage.id,
              _ChatMessageStatus.failedSave,
            );
            _addChatNotification(
              messageId: userMessage.id,
              message:
                  '${localize('Could not save the cached exchange', 'Percakapan sementara gagal disimpan')}: $error',
            );
            return;
          }
          _messagesNeedingCleanup
            ..remove(userMessage.id)
            ..remove(aiMessage.id);
          _updateExchangeStatuses(
            userMessage.id,
            aiMessage.id,
            _ChatMessageStatus.sent,
          );
          _removeNotificationsForMessage(userMessage.id);
        })
        .catchError((Object error, StackTrace stackTrace) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stackTrace,
              library: 'CheyaVerse chat',
              context: ErrorDescription('while retrying a local chat save'),
            ),
          );
          _addChatNotification(messageId: userMessage.id, message: '$error');
        });
  }

  Future<void> _clearAllMessages() async {
    await _textSendQueue;
    await _chatMessageStore.deleteAllMessages();
    if (!mounted) return;
    final voiceNotePaths = _messages
        .map((message) => message.voiceNote?.path)
        .whereType<String>()
        .toList(growable: false);
    setState(() {
      _messages.clear();
      _chatNotifications.clear();
      _unreadNotificationIds.clear();
      _messagesNeedingCleanup.clear();
      _expandedMessages.clear();
    });
    for (final path in voiceNotePaths) {
      unawaited(_tryDeleteTemporaryVoiceFile(path));
    }
  }

  Future<void> _replaceAllMessages(List<ChatMessageRecord> messages) async {
    await _textSendQueue;
    await _chatMessageStore.replaceMessages(messages);
    if (!mounted) return;
    final oldVoicePaths = _messages
        .map((message) => message.voiceNote?.path)
        .whereType<String>()
        .toList(growable: false);
    setState(() {
      _messages
        ..clear()
        ..addAll(
          messages.map(
            (record) =>
                _ChatMessage.fromRecord(record)
                    .withStatus(_ChatMessageStatus.sent),
          ),
        );
      _chatNotifications.clear();
      _unreadNotificationIds.clear();
      _messagesNeedingCleanup.clear();
      _expandedMessages.clear();
    });
    for (final path in oldVoicePaths) {
      unawaited(_tryDeleteTemporaryVoiceFile(path));
    }
    _scrollToLatestMessage();
  }

  void _openSettings() => unawaited(_showSettings());

  void _openGeminiSettings() => unawaited(_showSettings(openConfigure: true));

  Future<void> _showSettings({bool openConfigure = false}) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(
          uriLauncher: widget.uriLauncher ?? CheyaApp._launchEmailUri,
          appPreferences: widget.appPreferences,
          apiKeyStore: _apiKeyStore,
          onClearMessages: _clearAllMessages,
          onReadMessages: _chatMessageStore.getMessages,
          onImportMessages: _replaceAllMessages,
          openConfigureOnStart: openConfigure,
        ),
      ),
    );
    if (mounted) await _refreshApiKeyStatus();
  }

  Widget _buildNotificationsPanel() {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      key: const ValueKey('chat-notifications-panel'),
      width: double.infinity,
      child: Container(
        key: _notificationPanelKey,
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border.all(color: colors.outlineVariant),
          borderRadius: BorderRadius.circular(16),
        ),
        child: _chatNotifications.isEmpty
            ? Row(
                children: [
                  Icon(
                    CupertinoIcons.bell,
                    size: 19,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      appText(
                        context,
                        "You're all caught up.",
                        'Belum ada notifikasi baru.',
                      ),
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: ListView.separated(
                  shrinkWrap: true,
                  primary: false,
                  padding: EdgeInsets.zero,
                  itemCount: _chatNotifications.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 8, color: colors.outlineVariant),
                  itemBuilder: (context, index) {
                    final notification = _chatNotifications[index];
                    final canRetry = _messages.any(
                      (message) =>
                          message.id == notification.messageId &&
                          message.role == 'user' &&
                          (message.status == _ChatMessageStatus.failedSend ||
                              message.status == _ChatMessageStatus.failedSave),
                    );
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Icon(
                          CupertinoIcons.bell,
                          size: 19,
                          color: colors.error,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            notification.message,
                            style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        if (canRetry)
                          TextButton(
                            key: ValueKey(
                              'chat-notification-retry-${notification.messageId}',
                            ),
                            onPressed: () =>
                                _retryTextMessage(notification.messageId),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 30),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: Text(appText(context, 'Retry', 'Ulangi')),
                          ),
                      ],
                    );
                  },
                ),
              ),
      ),
    );
  }

  Widget _geminiSetupBanner() {
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('chat-gemini-setup-banner'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(LucideIcons.sparkles, size: 19, color: colors.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              appText(
                context,
                'Set up your Gemini API key to start chatting.',
                'Atur API key Gemini untuk mulai chat.',
              ),
              style: TextStyle(
                color: colors.onSurface,
                fontSize: 13,
                height: 1.25,
              ),
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            key: const ValueKey('chat-gemini-setup-button'),
            onPressed: _openGeminiSettings,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(appText(context, 'Set up', 'Atur')),
          ),
        ],
      ),
    );
  }

  Widget _buildChatLoadingSkeleton() {
    final colors = Theme.of(context).colorScheme;
    final skeletonColor = colors.onSurface.withValues(alpha: 0.08);

    Widget block({
      required double width,
      required double height,
      required double radius,
    }) => Container(
      width: math.min(width, MediaQuery.sizeOf(context).width - 48),
      height: height,
      decoration: BoxDecoration(
        color: skeletonColor,
        borderRadius: BorderRadius.circular(radius),
      ),
    );

    Widget assistantLines(List<double> widths) => Padding(
      padding: const EdgeInsets.only(left: 8, bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final width in widths) ...[
            block(width: width, height: 12, radius: 6),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );

    return Semantics(
      key: const ValueKey('chat-loading-skeleton'),
      label: appText(context, 'Loading chat history', 'Memuat riwayat chat'),
      liveRegion: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          MediaQuery.paddingOf(context).top + 82,
          16,
          _messageBottomPadding + MediaQuery.paddingOf(context).bottom + 12,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: block(width: 210, height: 48, radius: 22),
            ),
            const SizedBox(height: 22),
            assistantLines([250, 300, 180]),
            Align(
              alignment: Alignment.centerRight,
              child: block(width: 265, height: 64, radius: 22),
            ),
            const SizedBox(height: 22),
            assistantLines([300, 240, 190, 265]),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final headerBlurHeight = MediaQuery.paddingOf(context).top + 48;
    final headerBlurFadeHeight = headerBlurHeight * 0.52;
    final headerBlurSolidHeight = headerBlurHeight - headerBlurFadeHeight;
    final colors = Theme.of(context).colorScheme;
    final isId = isIndonesian(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _dismissNotificationsOutsidePanel,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: ColoredBox(
                key: const ValueKey('chat-body-background'),
                color: colors.surfaceContainerLowest,
              ),
            ),
            Positioned.fill(
              child: _isLoadingChatHistory
                  ? _buildChatLoadingSkeleton()
                  : _messages.isEmpty
                  ? Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          32,
                          MediaQuery.paddingOf(context).top + 136,
                          32,
                          32,
                        ),
                        child: Column(
                          key: const ValueKey('chat-empty-state'),
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              isId ? 'Ruang chat kamu' : 'Your chat room',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 25,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.5,
                              ),
                            ),
                            SizedBox(height: 10),
                            Text(
                              isId
                                  ? 'Percakapanmu akan muncul di sini.'
                                  : 'Your conversation will appear here.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: colors.onSurfaceVariant,
                                fontSize: 14,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => _composerFocusNode.unfocus(),
                      child: NotificationListener<ScrollNotification>(
                        onNotification: (notification) {
                          if (notification is ScrollUpdateNotification ||
                              notification is ScrollEndNotification) {
                            _updateScrollToBottomVisibility();
                          }
                          return false;
                        },
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final viewportWidth = constraints.maxWidth;
                            return ListView.builder(
                              key: const ValueKey('chat-message-list'),
                              controller: _messageScrollController,
                              physics: const BouncingScrollPhysics(
                                parent: AlwaysScrollableScrollPhysics(),
                              ),
                              padding: EdgeInsets.fromLTRB(
                                8,
                                MediaQuery.paddingOf(context).top + 72,
                                8,
                                MediaQuery.paddingOf(context).bottom +
                                    _messageBottomPadding,
                              ),
                              itemCount: _messages.length,
                              itemBuilder: (context, index) {
                                final message = _messages[index];
                                final voiceNote = message.voiceNote;
                                final isUser = message.role == 'user';
                                if (!isUser && !message.isVoiceNote) {
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        SizedBox(
                                          key: ValueKey(
                                            'chat-message-bubble-$index',
                                          ),
                                          width: viewportWidth - 16,
                                          child: _buildMessageText(
                                            message.text ?? '',
                                            index,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        _buildAiMessageActions(
                                          index,
                                          width: viewportWidth - 16,
                                        ),
                                      ],
                                    ),
                                  );
                                }
                                final canRetry =
                                    isUser &&
                                    (message.status ==
                                            _ChatMessageStatus.failedSend ||
                                        message.status ==
                                            _ChatMessageStatus.failedSave);
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Row(
                                    mainAxisAlignment: isUser
                                        ? MainAxisAlignment.end
                                        : MainAxisAlignment.start,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      if (canRetry)
                                        IconButton(
                                          key: ValueKey(
                                            'chat-message-retry-${message.id}',
                                          ),
                                          onPressed: () =>
                                              _retryTextMessage(message.id),
                                          tooltip: appText(
                                            context,
                                            'Retry message',
                                            'Coba kirim ulang',
                                          ),
                                          style: IconButton.styleFrom(
                                            fixedSize: const Size(32, 36),
                                            minimumSize: const Size(32, 36),
                                            maximumSize: const Size(32, 36),
                                            padding: EdgeInsets.zero,
                                            tapTargetSize: MaterialTapTargetSize
                                                .shrinkWrap,
                                          ),
                                          icon: Transform.translate(
                                            offset: const Offset(0, 9.5),
                                            child: Icon(
                                              LucideIcons.rotateCcw,
                                              size: 17,
                                              color: colors.error,
                                            ),
                                          ),
                                        ),
                                      Flexible(
                                        child: Container(
                                          key: ValueKey(
                                            'chat-message-bubble-$index',
                                          ),
                                          constraints: BoxConstraints(
                                            maxWidth:
                                                (viewportWidth - 16) * 0.86,
                                          ),
                                          padding: !message.isVoiceNote
                                              ? const EdgeInsets.symmetric(
                                                  horizontal: 12,
                                                  vertical: 4,
                                                )
                                              : const EdgeInsets.symmetric(
                                                  horizontal: 10,
                                                  vertical: 8,
                                                ),
                                          decoration: BoxDecoration(
                                            color:
                                                Theme.of(context).brightness ==
                                                    Brightness.dark
                                                ? colors.surfaceContainerHigh
                                                : const Color(0xFF28292E),
                                            borderRadius:
                                                const BorderRadius.only(
                                                  topLeft: Radius.circular(16),
                                                  topRight: Radius.circular(16),
                                                  bottomLeft: Radius.circular(
                                                    16,
                                                  ),
                                                  bottomRight: Radius.circular(
                                                    4,
                                                  ),
                                                ),
                                          ),
                                          child: voiceNote == null
                                              ? message.isVoiceNote
                                                    ? _buildExpiredVoiceNoteBubble(
                                                        message,
                                                      )
                                                    : _buildMessageText(
                                                        message.text ?? '',
                                                        index,
                                                      )
                                              : _buildVoiceNoteBubble(
                                                  voiceNote,
                                                ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ),
            ),
            if (_apiKeyConfigured == false || _notificationsOpen)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 60,
                left: 8,
                right: 8,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_apiKeyConfigured == false) _geminiSetupBanner(),
                    if (_apiKeyConfigured == false && _notificationsOpen)
                      const SizedBox(height: 8),
                    if (_notificationsOpen) _buildNotificationsPanel(),
                  ],
                ),
              ),
            if (_showScrollToBottom)
              Positioned(
                right: 10,
                bottom:
                    MediaQuery.paddingOf(context).bottom +
                    _messageBottomPadding -
                    8,
                child: Material(
                  color: colors.surface,
                  shape: const CircleBorder(),
                  child: InkWell(
                    key: const ValueKey('chat-scroll-to-bottom'),
                    customBorder: const CircleBorder(),
                    onTap: _scrollToLatestMessage,
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: colors.outlineVariant),
                      ),
                      child: Icon(
                        CupertinoIcons.arrow_down,
                        size: 20,
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: headerBlurHeight,
              child: ClipRect(
                key: const ValueKey('chat-header-blur-region'),
                child: Stack(
                  children: [
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: headerBlurSolidHeight,
                      child: ClipRect(
                        child: BackdropFilter(
                          key: const ValueKey('chat-header-backdrop-blur'),
                          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                          child: ColoredBox(
                            key: const ValueKey('chat-header-blur-layer'),
                            color: colors.surface.withValues(alpha: 0.01),
                          ),
                        ),
                      ),
                    ),
                    for (var index = 0; index < 8; index++)
                      Positioned(
                        top:
                            headerBlurSolidHeight +
                            headerBlurFadeHeight * index / 8,
                        left: 0,
                        right: 0,
                        height: headerBlurFadeHeight / 8,
                        child: ClipRect(
                          child: BackdropFilter(
                            key: ValueKey('chat-header-blur-fade-$index'),
                            filter: ImageFilter.blur(
                              sigmaX: 10 * (7 - index) / 8,
                              sigmaY: 10 * (7 - index) / 8,
                            ),
                            child: ColoredBox(
                              color: colors.surface.withValues(alpha: 0.01),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Container(
                            key: const ValueKey('chat-header-capsule'),
                            height: 48,
                            padding: const EdgeInsets.fromLTRB(2, 0, 6, 0),
                            decoration: BoxDecoration(
                              color: colors.surface,
                              border: Border.all(color: colors.outlineVariant),
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: Row(
                              children: [
                                ClipOval(
                                  child: Image.asset(
                                    'assets/cheya.jpg',
                                    width: 44,
                                    height: 44,
                                    fit: BoxFit.cover,
                                    semanticLabel: 'CheyaVerse',
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              'cheyaverse',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: colors.onSurface,
                                                fontSize: 17,
                                                height: 1.15,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                          SizedBox(width: 2),
                                          Image(
                                            key: const ValueKey(
                                              'chat-header-badge',
                                            ),
                                            image: AssetImage(
                                              'assets/badge.png',
                                            ),
                                            width: 19,
                                            height: 19,
                                          ),
                                        ],
                                      ),
                                      Text(
                                        appText(
                                          context,
                                          'Always here for you',
                                          'Selalu ada untukmu',
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: colors.onSurfaceVariant,
                                          fontSize: 12,
                                          height: 1.4,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    IconButton(
                                      key: _notificationButtonKey,
                                      onPressed: _toggleNotifications,
                                      tooltip: appText(
                                        context,
                                        'Notifications',
                                        'Notifikasi',
                                      ),
                                      icon: const Icon(
                                        CupertinoIcons.bell,
                                        size: 23,
                                      ),
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    if (_unreadNotificationIds.isNotEmpty)
                                      Positioned(
                                        key: const ValueKey(
                                          'chat-notifications-unread-count',
                                        ),
                                        right: 3,
                                        top: 2,
                                        child: IgnorePointer(
                                          child: Container(
                                            constraints: const BoxConstraints(
                                              minWidth: 17,
                                              minHeight: 17,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                            ),
                                            decoration: BoxDecoration(
                                              color: colors.error,
                                              borderRadius:
                                                  BorderRadius.circular(9),
                                            ),
                                            alignment: Alignment.center,
                                            child: Text(
                                              _unreadNotificationIds.length > 9
                                                  ? '9+'
                                                  : '${_unreadNotificationIds.length}',
                                              style: TextStyle(
                                                color: colors.onError,
                                                fontSize: 10,
                                                height: 1,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          key: const ValueKey('chat-header-actions-capsule'),
                          height: 52,
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          decoration: BoxDecoration(
                            color: colors.surface,
                            border: Border.all(color: colors.outlineVariant),
                            borderRadius: BorderRadius.circular(26),
                          ),
                          child: Row(
                            children: [
                              IconButton(
                                onPressed: () =>
                                    widget.onReportProblem(context),
                                tooltip: appText(
                                  context,
                                  'Report a problem',
                                  'Laporkan masalah',
                                ),
                                icon: const Icon(LucideIcons.bug, size: 20),
                                visualDensity: VisualDensity.compact,
                              ),
                              IconButton(
                                onPressed: _openSettings,
                                tooltip: appText(
                                  context,
                                  'Settings',
                                  'Pengaturan',
                                ),
                                icon: const Icon(
                                  LucideIcons.settings,
                                  size: 20,
                                ),
                                visualDensity: VisualDensity.compact,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  width: double.infinity,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: FractionallySizedBox(
                            widthFactor: 1,
                            heightFactor: 0.552,
                            child: ColoredBox(
                              key: const ValueKey('chat-footer-backdrop'),
                              color: colors.surface,
                            ),
                          ),
                        ),
                      ),
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                          child: Container(
                            key: const ValueKey('chat-composer-capsule'),
                            constraints: const BoxConstraints(minHeight: 52),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.surface,
                              border: Border.all(color: colors.outlineVariant),
                              borderRadius: BorderRadius.circular(30),
                            ),
                            child: _composerContent(
                              keyboardVisible: keyboardVisible,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class VoiceNoteWaveformPainter extends CustomPainter {
  const VoiceNoteWaveformPainter(this.heights, this.progress);

  final List<int> heights;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (heights.isEmpty || size.width <= 0 || size.height <= 0) return;
    final barWidth = math.min(2.4, size.width / (heights.length * 1.8));
    final step = size.width / heights.length;
    final playedPaint = Paint()
      ..color = const Color(0xFFA77BD0)
      ..style = PaintingStyle.fill;
    final remainingPaint = Paint()
      ..color = const Color(0xFF92939A)
      ..style = PaintingStyle.fill;
    for (var index = 0; index < heights.length; index++) {
      final barHeight = (heights[index] / 28 * size.height)
          .clamp(3.0, size.height)
          .toDouble();
      final left = index * step + (step - barWidth) / 2;
      final top = (size.height - barHeight) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, top, barWidth, barHeight),
          Radius.circular(barWidth / 2),
        ),
        (index + 0.5) / heights.length <= progress
            ? playedPaint
            : remainingPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant VoiceNoteWaveformPainter oldDelegate) =>
      !listEquals(heights, oldDelegate.heights) ||
      progress != oldDelegate.progress;
}

class VoicePlaybackIconPainter extends CustomPainter {
  const VoicePlaybackIconPainter({
    required this.isPlaying,
    this.color = const Color(0xFFA77BD0),
  });

  final bool isPlaying;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    if (isPlaying) {
      final barWidth = size.width * 0.24;
      final gap = size.width * 0.16;
      final left = (size.width - (barWidth * 2 + gap)) / 2;
      final top = size.height * 0.2;
      final barHeight = size.height * 0.6;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, top, barWidth, barHeight),
          Radius.circular(barWidth / 2),
        ),
        paint,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left + barWidth + gap, top, barWidth, barHeight),
          Radius.circular(barWidth / 2),
        ),
        paint,
      );
      return;
    }

    final path = Path()
      ..moveTo(size.width * 0.18, size.height * 0.18)
      ..lineTo(size.width * 0.83, size.height * 0.5)
      ..lineTo(size.width * 0.18, size.height * 0.82)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant VoicePlaybackIconPainter oldDelegate) =>
      isPlaying != oldDelegate.isPlaying || color != oldDelegate.color;
}

class _ChatCodeBlockBuilder extends MarkdownElementBuilder {
  _ChatCodeBlockBuilder({required this.isUser});

  final bool isUser;

  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.textContent.trimRight();
    var codeClass = element.attributes['class'] ?? '';
    for (final child in element.children ?? const <md.Node>[]) {
      if (child case final md.Element childElement) {
        codeClass = childElement.attributes['class'] ?? codeClass;
        if (codeClass.isNotEmpty) break;
      }
    }
    final languageMatch = RegExp(r'language-([\w+#.-]+)').firstMatch(codeClass);
    final language = languageMatch?.group(1) ?? 'code';
    return _ChatCodeBlock(code: code, language: language, isUser: isUser);
  }
}

class _ChatCodeBlock extends StatefulWidget {
  const _ChatCodeBlock({
    required this.code,
    required this.language,
    required this.isUser,
  });

  final String code;
  final String language;
  final bool isUser;

  @override
  State<_ChatCodeBlock> createState() => _ChatCodeBlockState();
}

class _ChatCodeBlockState extends State<_ChatCodeBlock> {
  Timer? _copiedTimer;
  bool _copied = false;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyCode() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    showAppToast(context, appText(context, 'Code copied', 'Kode disalin'));
    _copiedTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final lines = widget.code.split('\n');
    final digitCount = lines.length.toString().length;
    final lineNumberWidth = 10 + digitCount * 8.0;
    final blockTextColor = widget.isUser ? Colors.white : colors.onSurface;
    final blockBackground = widget.isUser
        ? const Color(0xFF35363B)
        : colors.surfaceContainerLowest;
    final headerBackground = widget.isUser
        ? const Color(0xFF414248)
        : colors.surfaceContainerHigh;
    final borderColor = widget.isUser
        ? Colors.white.withValues(alpha: 0.18)
        : colors.outlineVariant;
    final codeStyle = TextStyle(
      color: blockTextColor,
      fontFamily: 'monospace',
      fontSize: 12,
      height: 1.4,
    );
    return Container(
      decoration: BoxDecoration(
        color: blockBackground,
        border: Border.all(color: borderColor),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            key: const ValueKey('chat-code-block-header'),
            height: 25,
            padding: const EdgeInsets.only(left: 10, right: 0),
            color: headerBackground,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.language,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('chat-code-copy-button'),
                  onPressed: _copyCode,
                  tooltip: appText(context, 'Copy code', 'Salin kode'),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: 26,
                    height: 24,
                  ),
                  icon: Icon(
                    _copied ? LucideIcons.check : LucideIcons.copy,
                    size: 15,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: SingleChildScrollView(
              scrollDirection: Axis.vertical,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Padding(
                  padding: const EdgeInsets.only(
                    left: 4,
                    right: 10,
                    top: 8,
                    bottom: 8,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        key: const ValueKey('chat-code-line-numbers'),
                        width: lineNumberWidth,
                        child: SelectableText(
                          List.generate(
                            lines.length,
                            (index) => '${index + 1}',
                          ).join('\n'),
                          textAlign: TextAlign.right,
                          style: codeStyle.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SelectableText(widget.code, style: codeStyle),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AttachmentMenuButton extends StatelessWidget {
  const _AttachmentMenuButton({
    required this.icon,
    required this.label,
    required this.keyName,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String keyName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: 58,
      child: InkWell(
        key: ValueKey('attachment-choice-$keyName'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              Icon(icon, size: 23, color: colors.onSurfaceVariant),
              const SizedBox(width: 16),
              Text(
                label,
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 17,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
