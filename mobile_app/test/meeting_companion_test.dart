import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sobriety_copilot_mobile/config/app_config.dart';
import 'package:sobriety_copilot_mobile/data/models/chat_models.dart';
import 'package:sobriety_copilot_mobile/data/repositories/chat_repository_interface.dart';
import 'package:sobriety_copilot_mobile/features/chat/meeting_companion_sheet.dart';
import 'package:sobriety_copilot_mobile/features/chat/meeting_notes.dart';
import 'package:sobriety_copilot_mobile/features/personal_memory/memory_distiller.dart';
import 'package:sobriety_copilot_mobile/features/personal_memory/personal_memory.dart';
import 'package:sobriety_copilot_mobile/providers.dart';

class _ModeRecordingRepo implements ChatRepository {
  final List<String?> modes = [];
  final List<String> messages = [];

  @override
  Stream<ChatEvent> sendMessage({
    required String message,
    required List<ChatMessage> history,
    List<String>? categories,
    String? tone,
    bool showThinking = false,
    String? userId,
    List<String>? images,
    String? audio,
    String? audioFormat,
    String? clientContext,
    String? mode,
  }) async* {
    messages.add(message);
    modes.add(mode);
    yield const TokenEvent('Response');
    yield const DoneEvent();
  }
}

class _FixedDistiller implements MemoryDistiller {
  _FixedDistiller(this.result);
  final DistillResult result;

  @override
  DistillTransport get transport => throw UnimplementedError();

  @override
  Future<DistillResult> distill(
    List<ChatMessage> transcript, {
    Map<String, dynamic>? existingMemoryDigest,
    bool suggestMode = false,
  }) async => result;
}

class _FakeLocalTransport implements DistillTransport {
  _FakeLocalTransport(this.reply);
  final String reply;

  @override
  Future<String> complete(String prompt) async => reply;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('default tone is warm and reflective/factual tones are exposed', () {
    expect(kDefaultTone, 'warm');
    final ids = kTones.map((t) => t.id).toList();
    expect(ids, containsAll(['warm', 'reflective', 'balanced', 'factual', 'brief']));
  });

  test('MemoryDistiller filters question-like facts and parses superseded_facts',
      () async {
    final raw = jsonEncode({
      'new_facts': [
        'tell me about the two ideas in the first step',
        'What is Step 3?',
        'Has a sponsor',
      ],
      'superseded_facts': ['Actively seeking a first sponsor'],
      'threads': [],
    });
    final distiller = MemoryDistiller(transport: _FakeLocalTransport(raw));
    final result = await distiller.distill([
      ChatMessage.user('I got a sponsor yesterday!'),
      ChatMessage.assistantPlaceholder().copyWith(text: 'That is a big step.'),
    ]);
    expect(result.newFacts, ['Has a sponsor']);
    expect(result.supersededFacts, ['Actively seeking a first sponsor']);
  });

  test('ChatNotifier forwards meeting/chair mode and supersedes outdated facts',
      () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final repo = _ModeRecordingRepo();
    final distiller = _FixedDistiller(
      const DistillResult(
        newFacts: ['Has a sponsor'],
        supersededFacts: ['Actively seeking a first sponsor'],
        threads: [],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        chatRepositoryProvider.overrideWithValue(repo),
        distillerProvider.overrideWithValue(distiller),
      ],
    );
    addTearDown(container.dispose);

    await container
        .read(personalMemoryProvider.notifier)
        .addFact('Actively seeking a first sponsor', 'old-conv');

    final chat = container.read(chatNotifierProvider.notifier);
    chat.setMode('meeting', meetingTopic: 'Acceptance');
    expect(container.read(chatNotifierProvider).isMeetingMode, isTrue);

    await chat.sendMessage('Acceptance');
    expect(repo.modes.last, 'meeting');

    chat.exitMeetingMode();
    expect(container.read(chatNotifierProvider).isMeetingMode, isFalse);

    // Second turn triggers distillation (>= 4 messages total) and supersedes
    // the outdated sponsor-seeking fact.
    await chat.sendMessage('I got a sponsor today');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(repo.modes.last, isNull);

    final facts =
        container.read(personalMemoryProvider).facts.map((f) => f.text).toList();
    expect(facts, ['Has a sponsor']);
  });

  test('MeetingNotesNotifier persists notes, builds unpack prompt, and marks unpacked',
      () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    final notifier = container.read(meetingNotesProvider.notifier);
    final n1 = await notifier.addNote(
      'Fear is faith in the wrong direction',
      topic: 'As Bill Sees It p. 221',
    );
    expect(n1, isNotNull);
    expect(container.read(meetingNotesProvider).length, 1);

    final prompt = buildMeetingUnpackPrompt(
      container.read(meetingNotesProvider),
    );
    expect(prompt, contains('As Bill Sees It p. 221'));
    expect(prompt, contains('Fear is faith in the wrong direction'));

    await notifier.markUnpacked([n1!.id]);
    expect(container.read(meetingNotesProvider).single.unpacked, isTrue);

    // Reload into a fresh container to verify SharedPreferences persistence.
    final container2 = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container2.dispose);
    final reloaded = container2.read(meetingNotesProvider);
    expect(reloaded.single.text, 'Fear is faith in the wrong direction');
    expect(reloaded.single.unpacked, isTrue);
  });

  testWidgets('MeetingCompanionSheet selects topic study and chairing modes',
      (tester) async {
    MeetingCompanionChoice? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder:
                (ctx) => ElevatedButton(
                  onPressed: () async {
                    result = await showModalBottomSheet<MeetingCompanionChoice>(
                      context: ctx,
                      isScrollControlled: true,
                      builder: (_) => const SizedBox(
                        height: 600,
                        child: MeetingCompanionSheet(),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Acceptance'));
    await tester.pumpAndSettle();
    expect(result?.kind, 'meeting');
    expect(result?.topic, 'Acceptance');

    // Re-open and test Chairing mode -> "Pick a topic for me".
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chairing a meeting'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pick a topic for me'));
    await tester.pumpAndSettle();
    expect(result?.kind, 'chair');
    expect(result?.prompt, contains('chairing a recovery meeting'));
  });
}
