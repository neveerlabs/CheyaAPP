import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cheya_app/chat_backend.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'Gemini receives timestamps as metadata with the persona instruction',
    () async {
      http.Request? capturedRequest;
      final client = MockClient((request) async {
        capturedRequest = request;
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'Gemini reply'},
                  ],
                },
              },
            ],
          }),
          200,
        );
      });
      final service = GeminiRestChatService(client: client);
      final messages = [
        const ChatMessageRecord(
          id: 'user-id',
          role: 'user',
          type: 'text',
          content: 'Hi Gemini',
          timestamp: 'Senin, 1 Januari 2024, 10:00',
          createdAtUtc: 1,
        ),
        const ChatMessageRecord(
          id: 'ai-id',
          role: 'ai',
          type: 'text',
          content: 'Sunday, 1 November 2026, 10:01\nHello',
          timestamp: 'Senin, 1 Januari 2024, 10:01',
          createdAtUtc: 2,
        ),
      ];

      final reply = await service.generateReply(
        apiKey: 'secret-key',
        conversation: messages,
        userName: 'Cheya',
      );
      final request = capturedRequest!;
      final payload = jsonDecode(request.body) as Map<String, dynamic>;
      final contents = payload['contents'] as List<dynamic>;

      expect(reply, 'Gemini reply');
      expect(request.method, 'POST');
      expect(request.url.path, '/v1beta/models/$geminiModelId:generateContent');
      expect(request.url.queryParameters, isEmpty);
      expect(request.headers['x-goog-api-key'], 'secret-key');
      final systemInstruction =
          ((payload['systemInstruction'] as Map<String, dynamic>)['parts']
                      as List<dynamic>)
                  .single
              as Map<String, dynamic>;
      expect(systemInstruction['text'], contains('CheyaVerse'));
      expect(systemInstruction['text'], contains('"Cheya"'));
      expect(
        systemInstruction['text'],
        contains('if the user asks when a message was sent'),
      );
      expect(contents, [
        {
          'role': 'user',
          'parts': [
            {
              'text': '[Internal message timestamp: Senin, 1 Januari 2024, 10:00 / 1970-01-01T00:00:00.000001Z UTC]\nUser message:\nHi Gemini',
            },
          ],
        },
        {
          'role': 'model',
          'parts': [
            {
              'text': '[Internal message timestamp: Senin, 1 Januari 2024, 10:01 / 1970-01-01T00:00:00.000002Z UTC]\nAI message:\nHello',
            },
          ],
        },
      ]);

      client.close();
    },
  );

  test(
    'backup JSON preserves complete message records and rejects invalid data',
    () {
      final records = [
        const ChatMessageRecord(
          id: 'user-id',
          role: 'user',
          type: 'voice_note',
          content: 'Voice transcript',
          timestamp: 'Senin, 1 Januari 2024, 10:00',
          createdAtUtc: 1,
        ),
        const ChatMessageRecord(
          id: 'ai-id',
          role: 'ai',
          type: 'text',
          content: 'Reply',
          timestamp: 'Senin, 1 Januari 2024, 10:01',
          createdAtUtc: 2,
        ),
      ];
      final backup = encodeChatMessageExport(
        records,
        exportedAt: DateTime.utc(2024),
      );

      expect(
        decodeChatMessageExport(backup)
            .map((message) => message.toMap())
            .toList(),
        records.map((message) => message.toMap()).toList(),
      );
      expect(records.last.role, 'model');
      expect(
        decodeChatMessageExport(
          backup.replaceFirst('"role": "model"', '"role": "ai"'),
        ).last.role,
        'model',
      );
      expect(
        () => decodeChatMessageExport(
          '{"format":"unknown","version":1,"messages":[]}',
        ),
        throwsFormatException,
      );
      expect(
        () => decodeChatMessageExport(
          encodeChatMessageExport([records.first, records.first]),
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'profile context is included only when relevant to the latest message',
    () {
      const context = 'The user has a cat named Luna.';
      final stylePrompt = buildGeminiSystemInstruction(
        communicationStyle: 'Warm and casual',
        responsePreferences: 'Keep answers brief',
        personalContext: context,
        latestMessage: 'Tell me something about cats',
      );
      final unrelatedPrompt = buildGeminiSystemInstruction(
        personalContext: context,
        latestMessage: 'How does photosynthesis work?',
      );

      expect(stylePrompt, contains('Warm and casual'));
      expect(stylePrompt, contains('Keep answers brief'));
      expect(stylePrompt, contains(context));
      expect(unrelatedPrompt, isNot(contains(context)));
    },
  );

  test('Gemini errors are surfaced without including the API key', () async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'error': {'message': 'Invalid API key'},
        }),
        401,
      ),
    );
    final service = GeminiRestChatService(client: client);

    await expectLater(
      service.generateReply(apiKey: 'secret-key', conversation: const []),
      throwsA(
        isA<GeminiApiException>()
            .having(
              (error) => error.message,
              'message',
              contains('Invalid API key'),
            )
            .having(
              (error) => error.message,
              'message',
              isNot(contains('secret-key')),
            ),
      ),
    );
    client.close();
  });

  test('Gemini text replies stream incremental SSE chunks', () async {
    final events = [
      {
        'candidates': [
          {
            'content': {
              'parts': [
                {'text': 'First '},
              ],
            },
          },
        ],
      },
      {
        'candidates': [
          {
            'content': {
              'parts': [
                {'text': 'second'},
              ],
            },
          },
        ],
      },
    ];
    http.Request? capturedRequest;
    final client = MockClient((request) async {
      capturedRequest = request;
      return http.Response(
        events.map((event) => 'data: ${jsonEncode(event)}\n\n').join(),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });
    final service = GeminiRestChatService(client: client);
    final chunks = <String>[];
    final reply = await service.generateReplyStream(
      apiKey: 'secret-key',
      conversation: const [
        ChatMessageRecord(
          id: 'user-id',
          role: 'user',
          type: 'text',
          content: 'Hi Gemini',
          timestamp: 'Minggu, 1 November 2026, 10:00',
          createdAtUtc: 1,
        ),
      ],
      onChunk: (chunk) async => chunks.add(chunk),
      userName: 'Cheya',
    );

    expect(reply, 'First second');
    expect(chunks, ['First ', 'second']);
    expect(capturedRequest!.url.path, endsWith(':streamGenerateContent'));
    expect(capturedRequest!.url.queryParameters, {'alt': 'sse'});
    expect(capturedRequest!.headers['x-goog-api-key'], 'secret-key');
    final payload = jsonDecode(capturedRequest!.body) as Map<String, dynamic>;
    final contents = payload['contents'] as List<dynamic>;
    expect(
      ((contents.single as Map<String, dynamic>)['parts'] as List).single,
      {
        'text': '[Internal message timestamp: Minggu, 1 November 2026, 10:00 / 1970-01-01T00:00:00.000001Z UTC]\nUser message:\nHi Gemini',
      },
    );
    final systemInstruction =
        ((payload['systemInstruction'] as Map<String, dynamic>)['parts']
                    as List<dynamic>)
                .single
            as Map<String, dynamic>;
    expect(systemInstruction['text'], contains('"Cheya"'));
    client.close();
  });

  test(
    'failed Gemini API keys are cached by fingerprint, never plaintext',
    () async {
      final cache = GeminiApiFailureCache();
      await cache.markFailed('secret-api-key');

      final preferences = await SharedPreferences.getInstance();
      final cachedValues = preferences.getStringList(
        'gemini.failedApiKeyFingerprints',
      )!;
      expect(cachedValues, [cache.fingerprint('secret-api-key')]);
      expect(cachedValues.join(), isNot(contains('secret-api-key')));
      expect(await cache.readFailedKeyFingerprints(), cachedValues.toSet());

      await cache.retainConfiguredKeys(['new-api-key']);
      expect(await cache.readFailedKeyFingerprints(), isEmpty);
    },
  );

  test(
    'Gemini receives AAC voice notes and returns transcript plus reply',
    () async {
      http.Request? capturedRequest;
      final client = MockClient((request) async {
        capturedRequest = request;
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'text': jsonEncode({
                        'transcript': 'Tolong jelaskan ini',
                        'reply': 'Tentu, aku jelaskan.',
                      }),
                    },
                  ],
                },
              },
            ],
          }),
          200,
        );
      });
      final service = GeminiRestChatService(client: client);
      final response = await service.generateVoiceNoteReply(
        apiKey: 'secret-key',
        conversation: const [
          ChatMessageRecord(
            id: 'voice-history-id',
            role: 'user',
            type: 'voice_note',
            content: 'Apa kabar?',
            timestamp: 'Senin, 1 Januari 2024, 10:00',
            createdAtUtc: 1,
          ),
        ],
        audioBytes: [1, 2, 3, 4],
        mimeType: 'audio/mp4',
        userName: 'Cheya',
      );
      final request = capturedRequest!;
      final payload = jsonDecode(request.body) as Map<String, dynamic>;
      final contents = payload['contents'] as List<dynamic>;
      final historyParts =
          (contents.first as Map<String, dynamic>)['parts'] as List<dynamic>;
      final voiceParts =
          (contents.last as Map<String, dynamic>)['parts'] as List<dynamic>;
      final inlineData =
          (voiceParts.single as Map<String, dynamic>)['inlineData']
              as Map<String, dynamic>;

      expect(response.transcript, 'Tolong jelaskan ini');
      expect(response.reply, 'Tentu, aku jelaskan.');
      expect(request.headers['x-goog-api-key'], 'secret-key');
      expect(
        (historyParts.single as Map<String, dynamic>)['text'],
        contains('[Internal message timestamp: Senin, 1 Januari 2024, 10:00'),
      );
      expect(
        (historyParts.single as Map<String, dynamic>)['text'],
        contains('Voice note transcript:\n[Voice note transcript]\nApa kabar?'),
      );
      final systemInstruction =
          ((payload['systemInstruction'] as Map<String, dynamic>)['parts']
                      as List<dynamic>)
                  .single
              as Map<String, dynamic>;
      expect(systemInstruction['text'], contains('"Cheya"'));
      expect(systemInstruction['text'], contains('voice note'));
      expect(inlineData, {'mimeType': 'audio/mp4', 'data': 'AQIDBA=='});
      expect(payload['generationConfig'], {
        'responseMimeType': 'application/json',
        'responseSchema': {
          'type': 'OBJECT',
          'properties': {
            'transcript': {'type': 'STRING'},
            'reply': {'type': 'STRING'},
          },
          'required': ['transcript', 'reply'],
        },
      });
      client.close();
    },
  );

  test('UUIDs are version 4 and timestamps use Indonesian local date text', () {
    final id = createUuidV4();
    final timestamp = formatIndonesianTimestamp(DateTime(2024, 1, 1, 10, 5));

    expect(
      id,
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    expect(timestamp, 'Senin, 1 Januari 2024, 10:05');
  });
}
