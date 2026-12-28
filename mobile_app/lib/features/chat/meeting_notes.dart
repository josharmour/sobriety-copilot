import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:sobriety_copilot_mobile/features/personal_memory/memory_sheet.dart';
import 'package:sobriety_copilot_mobile/features/personal_memory/personal_memory.dart';
import 'package:sobriety_copilot_mobile/providers.dart';
import 'package:sobriety_copilot_mobile/theme/tokens.dart';
import 'package:sobriety_copilot_mobile/widgets.dart';

/// A quiet, on-device note jotted down during a recovery meeting to unpack
/// later in chat or bring to a sponsor. Stored locally in SharedPreferences —
/// never sent to the server unless the user explicitly chooses to unpack it.
class MeetingNote {
  final String id;
  final String text;
  final String? topic;
  final DateTime createdAt;
  final bool unpacked;

  const MeetingNote({
    required this.id,
    required this.text,
    this.topic,
    required this.createdAt,
    this.unpacked = false,
  });

  MeetingNote copyWith({
    String? text,
    String? topic,
    bool? unpacked,
  }) => MeetingNote(
    id: id,
    text: text ?? this.text,
    topic: topic ?? this.topic,
    createdAt: createdAt,
    unpacked: unpacked ?? this.unpacked,
  );

  factory MeetingNote.fromJson(Map<String, dynamic> json) => MeetingNote(
    id: (json['id'] as String?) ?? '',
    text: (json['text'] as String?) ?? '',
    topic: json['topic'] as String?,
    createdAt:
        DateTime.tryParse((json['created_at'] as String?) ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    unpacked: (json['unpacked'] as bool?) ?? false,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    if (topic != null && topic!.trim().isNotEmpty) 'topic': topic,
    'created_at': createdAt.toIso8601String(),
    'unpacked': unpacked,
  };
}

int _noteSeq = 0;

String _nextNoteId() {
  _noteSeq = (_noteSeq + 1) & 0x7fffffff;
  return 'mnote_${DateTime.now().microsecondsSinceEpoch}_$_noteSeq';
}

const int kMaxMeetingNotes = 40;

class MeetingNotesNotifier extends Notifier<List<MeetingNote>> {
  static const String prefsKey = 'meeting_notes_v1';

  @override
  List<MeetingNote> build() {
    final raw = ref.read(sharedPreferencesProvider).getString(prefsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return List.unmodifiable([
        for (final e in decoded.whereType<Map>())
          MeetingNote.fromJson(Map<String, dynamic>.from(e)),
      ]);
    } catch (_) {
      return const [];
    }
  }

  Future<MeetingNote?> addNote(String text, {String? topic}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final cleanTopic = topic?.trim();
    final note = MeetingNote(
      id: _nextNoteId(),
      text: trimmed.length <= 280 ? trimmed : trimmed.substring(0, 280),
      topic: (cleanTopic != null && cleanTopic.isNotEmpty) ? cleanTopic : null,
      createdAt: DateTime.now(),
    );
    var next = [...state, note];
    if (next.length > kMaxMeetingNotes) {
      next = next.sublist(next.length - kMaxMeetingNotes);
    }
    await _persist(next);
    return note;
  }

  Future<void> removeNote(String id) async {
    final next = state.where((n) => n.id != id).toList();
    if (next.length == state.length) return;
    await _persist(next);
  }

  Future<void> markUnpacked(Iterable<String> ids) async {
    final idSet = ids.toSet();
    if (idSet.isEmpty) return;
    final next = [
      for (final n in state)
        idSet.contains(n.id) ? n.copyWith(unpacked: true) : n,
    ];
    await _persist(next);
  }

  Future<void> clearAll() => _persist(const []);

  Future<void> _persist(List<MeetingNote> next) async {
    state = List.unmodifiable(next);
    await ref
        .read(sharedPreferencesProvider)
        .setString(prefsKey, jsonEncode(next.map((n) => n.toJson()).toList()));
  }
}

final meetingNotesProvider =
    NotifierProvider<MeetingNotesNotifier, List<MeetingNote>>(
      MeetingNotesNotifier.new,
    );

/// Builds a natural post-meeting prompt carrying the user's jotted notes into
/// an ordinary conversational chat.
String buildMeetingUnpackPrompt(List<MeetingNote> notes) {
  final topics = <String>{
    for (final n in notes)
      if (n.topic != null && n.topic!.trim().isNotEmpty) n.topic!.trim(),
  };
  final header =
      topics.isEmpty
          ? 'Here are the notes I jotted during my meeting earlier — help me unpack them, connect them to the literature, and see what might be worth bringing to my sponsor:'
          : 'Here are the notes I jotted during my meeting on ${topics.join(', ')} — help me unpack them, connect them to the literature, and see what might be worth bringing to my sponsor:';
  final lines = [for (final n in notes) '- ${n.text}'];
  return '$header\n${lines.join('\n')}';
}

/// Fast, quiet 1-field dialog to jot a thought during a meeting without
/// interrupting the room or sending a message to the model.
Future<String?> promptJotMeetingNote(
  BuildContext context, {
  String? topic,
}) async {
  final controller = TextEditingController();
  bool canSave = false;
  try {
    return await showDialog<String>(
      context: context,
      builder:
          (dialogContext) => StatefulBuilder(
            builder:
                (dialogContext, setDialogState) => AlertDialog(
                  title: const Text('Jot a meeting note'),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (topic != null && topic.trim().isNotEmpty) ...[
                        Text(
                          'Topic: ${topic.trim()}',
                          style: Theme.of(
                            dialogContext,
                          ).textTheme.bodySmall?.copyWith(
                            color:
                                Theme.of(
                                  dialogContext,
                                ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                      ],
                      TextField(
                        controller: controller,
                        autofocus: true,
                        minLines: 2,
                        maxLines: 4,
                        onChanged: (v) {
                          final next = v.trim().isNotEmpty;
                          if (next != canSave) {
                            setDialogState(() => canSave = next);
                          }
                        },
                        decoration: const InputDecoration(
                          hintText:
                              'A line that hit home, or something to ask your sponsor…',
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Saved quietly on this device. Unpack it in chat after the meeting.',
                        style: Theme.of(
                          dialogContext,
                        ).textTheme.bodySmall?.copyWith(
                          color:
                              Theme.of(
                                dialogContext,
                              ).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(null),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed:
                          canSave
                              ? () => Navigator.of(
                                dialogContext,
                              ).pop(controller.text.trim())
                              : null,
                      child: const Text('Save note'),
                    ),
                  ],
                ),
          ),
    );
  } finally {
    controller.dispose();
  }
}

/// Sheet to review, add, delete, or unpack jotted meeting notes.
class MeetingNotesSheet extends ConsumerWidget {
  final String? activeTopic;
  final ValueChanged<List<MeetingNote>> onUnpack;

  const MeetingNotesSheet({
    super.key,
    this.activeTopic,
    required this.onUnpack,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notes = ref.watch(meetingNotesProvider);
    final notifier = ref.read(meetingNotesProvider.notifier);
    final pending = notes.where((n) => !n.unpacked).toList().reversed.toList();
    final past = notes.where((n) => n.unpacked).toList().reversed.toList();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return AppSheet(
      header: const SheetHeader(
        icon: Icons.edit_note_outlined,
        title: 'Meeting notes',
        subtitle:
            'Jot quick thoughts during a meeting; unpack them in chat afterward.',
      ),
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Jot note'),
                onPressed: () async {
                  HapticFeedback.selectionClick();
                  final text = await promptJotMeetingNote(
                    context,
                    topic: activeTopic,
                  );
                  if (text != null && text.isNotEmpty) {
                    await notifier.addNote(text, topic: activeTopic);
                  }
                },
              ),
            ),
            if (pending.isNotEmpty) ...[
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: FilledButton.icon(
                  icon: const Icon(Icons.forum_outlined, size: 18),
                  label: Text('Unpack (${pending.length})'),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    Navigator.of(context).pop();
                    onUnpack(pending);
                  },
                ),
              ),
            ],
          ],
        ),
      ),
      children: [
        if (pending.isEmpty && past.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
            child: Text(
              'No meeting notes yet. Tap "Jot note" during a meeting to save a '
              'thought without interrupting the room.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        if (pending.isNotEmpty) ...[
          const SectionHeader('Ready to unpack'),
          for (final n in pending)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(n.text),
              subtitle: Text(
                [
                  if (n.topic != null) n.topic!,
                  agoFor(n.createdAt),
                ].join(' · '),
                style: theme.textTheme.bodySmall,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                    tooltip: 'Save to personal memory',
                    visualDensity: VisualDensity.compact,
                    onPressed: () async {
                      HapticFeedback.selectionClick();
                      await ref
                          .read(personalMemoryProvider.notifier)
                          .addFact(n.text, 'meeting-note');
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Saved to personal memory'),
                            duration: Duration(seconds: 3),
                          ),
                        );
                      }
                    },
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                    tooltip: 'Delete note',
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      notifier.removeNote(n.id);
                    },
                  ),
                ],
              ),
            ),
        ],
        if (past.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              'Previously unpacked (${past.length})',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            children: [
              for (final n in past)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(n.text),
                  subtitle: Text(
                    agoFor(n.createdAt),
                    style: theme.textTheme.bodySmall,
                  ),
                  trailing: IconButton(
                    icon: Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                    tooltip: 'Delete note',
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      notifier.removeNote(n.id);
                    },
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
