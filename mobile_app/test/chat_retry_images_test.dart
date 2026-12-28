import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sobriety_copilot_mobile/data/models/chat_models.dart';
import 'package:sobriety_copilot_mobile/data/repositories/chat_repository_interface.dart';
import 'package:sobriety_copilot_mobile/features/personal_memory/memory_distiller.dart';
import 'package:sobriety_copilot_mobile/providers.dart';

class _RecordingRepo implements ChatRepository {
  _RecordingRepo(this.scriptedTurns);
  final List<List<ChatEvent>> scriptedTurns;
  final List<(String, List<String>?)> calls = [];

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
    calls.add((message, images == null ? null : List<String>.from(images)));
    final turn = scriptedTurns.removeAt(0);
    for (final e in turn) {
      yield e;
    }
  }
}

class _NoDistill implements MemoryDistiller {
  @override
  DistillTransport get transport => throw UnimplementedError();

  @override
  Future<DistillResult> distill(
    List<ChatMessage> transcript, {
    Map<String, dynamic>? existingMemoryDigest,
    bool suggestMode = false,
  }) async =>
      const DistillResult(newFacts: [], threads: []);
}

Future<(ProviderContainer, _RecordingRepo)> _harness(
  List<List<ChatEvent>> turns,
) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();
  final repo = _RecordingRepo(turns);
  final container = ProviderContainer(overrides: [
    sharedPreferencesProvider.overrideWithValue(prefs),
    chatRepositoryProvider.overrideWithValue(repo),
    distillerProvider.overrideWithValue(_NoDistill()),
  ]);
  addTearDown(container.dispose);
  return (container, repo);
}

void main() {
  const sampleImage = 'data:image/jpeg;base64,/9j/4AAQSkZJRgABAQ==';

  test('retryLast preserves attached images for caption-less photo messages',
      () async {
    final (container, repo) = await _harness([
      [const ErrorEvent('Server error (413): Payload Too Large')],
      [const TokenEvent('That is page 221.'), const DoneEvent()],
    ]);

    final notifier = container.read(chatNotifierProvider.notifier);
    await notifier.sendMessage('', images: const [sampleImage]);
    expect(container.read(chatNotifierProvider).messages.last.isError, isTrue);

    await notifier.retryLast();

    expect(repo.calls.length, 2);
    expect(repo.calls[0].$1, '');
    expect(repo.calls[0].$2, [sampleImage]);
    expect(repo.calls[1].$1, '');
    expect(repo.calls[1].$2, [sampleImage]);
    final msgs = container.read(chatNotifierProvider).messages;
    expect(msgs.length, 2);
    expect(msgs.first.imageThumbs, [sampleImage]);
    expect(msgs.last.isError, isFalse);
    expect(msgs.last.text, 'That is page 221.');
  });
}
