import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:sobriety_copilot_mobile/config/capabilities.dart';
import 'package:sobriety_copilot_mobile/theme/tokens.dart';
import 'package:sobriety_copilot_mobile/widgets.dart';

/// Action returned by [MeetingCompanionSheet].
class MeetingCompanionChoice {
  /// `'meeting'` (scannable Meeting Card), `'chair'` (chairing prep),
  /// `'snap_camera'`, `'snap_gallery'`, or `'jot_note'`.
  final String kind;
  final String? prompt;
  final String? topic;

  const MeetingCompanionChoice({
    required this.kind,
    this.prompt,
    this.topic,
  });
}

const List<String> kMeetingTopics = [
  'Acceptance',
  'Step 1',
  'Step 3',
  'Resentment',
  'Fear',
  'Humility',
  'Gratitude',
  'Service',
  'Faith',
  'Letting Go',
  'Step 11',
  'Powerlessness',
];

/// Fast, quiet "At a Meeting" & Topic Study launcher sheet.
///
/// Designed for someone sitting in a meeting with 10–30 seconds:
/// - Snap the page being read in the room
/// - Look up today's reading or any meeting topic / book page
/// - Prep to chair/lead a topic meeting (readings + page numbers + questions)
/// - Quietly jot a meeting note for later
class MeetingCompanionSheet extends StatefulWidget {
  const MeetingCompanionSheet({super.key});

  @override
  State<MeetingCompanionSheet> createState() => _MeetingCompanionSheetState();
}

class _MeetingCompanionSheetState extends State<MeetingCompanionSheet> {
  final _topicCtrl = TextEditingController();
  bool _chairMode = false;

  @override
  void dispose() {
    _topicCtrl.dispose();
    super.dispose();
  }

  void _submitTopic(String raw) {
    final topic = raw.trim();
    if (topic.isEmpty) return;
    HapticFeedback.selectionClick();
    if (_chairMode) {
      Navigator.of(context).pop(
        MeetingCompanionChoice(
          kind: 'chair',
          topic: topic,
          prompt:
              'I am chairing a meeting on "$topic". Give me 2–3 short verified '
              'readings with exact page numbers, a brief opening framing, and '
              '3 open-ended discussion questions for the room.',
        ),
      );
    } else {
      Navigator.of(context).pop(
        MeetingCompanionChoice(
          kind: 'meeting',
          topic: topic,
          prompt:
              'I am at a meeting on "$topic". Give me a quick, scannable '
              'Meeting Card with the core idea, verified cross-references '
              'with page numbers, and 2–3 reflection sparks.',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return AppSheet(
      header: const SheetHeader(
        icon: Icons.menu_book_outlined,
        title: 'At a meeting',
        subtitle:
            'Quiet, scannable literature lookup and reflection sparks. Audio stays muted.',
      ),
      children: [
        // ── Quick room actions ───────────────────────────────────────────
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            if (supportsCameraAndOcr)
              FilledButton.tonalIcon(
                icon: const Icon(Icons.photo_camera_outlined, size: 18),
                label: const Text('Snap the page'),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  Navigator.of(context).pop(
                    const MeetingCompanionChoice(kind: 'snap_camera'),
                  );
                },
              ),
            OutlinedButton.icon(
              icon: const Icon(Icons.photo_library_outlined, size: 18),
              label: const Text('Page photo'),
              onPressed: () {
                HapticFeedback.selectionClick();
                Navigator.of(context).pop(
                  const MeetingCompanionChoice(kind: 'snap_gallery'),
                );
              },
            ),
            OutlinedButton.icon(
              icon: const Icon(AppIcons.today, size: 18),
              label: const Text("Today's reading"),
              onPressed: () {
                HapticFeedback.selectionClick();
                Navigator.of(context).pop(
                  const MeetingCompanionChoice(
                    kind: 'meeting',
                    topic: "Today's Daily Reflection",
                    prompt:
                        "Give me a quick, scannable Meeting Card for today's "
                        'Daily Reflection — heart of it, parallel passages with '
                        'page numbers, and 2–3 reflection sparks.',
                  ),
                );
              },
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.edit_note_outlined, size: 18),
              label: const Text('Jot a note'),
              onPressed: () {
                HapticFeedback.selectionClick();
                Navigator.of(context).pop(
                  const MeetingCompanionChoice(kind: 'jot_note'),
                );
              },
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),

        // ── Mode switch: Participating vs Chairing ───────────────────────
        Row(
          children: [
            Expanded(
              child: ChoiceChip(
                label: const Center(child: Text('Topic study')),
                selected: !_chairMode,
                onSelected: (_) => setState(() => _chairMode = false),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: ChoiceChip(
                label: const Center(child: Text('Chairing a meeting')),
                selected: _chairMode,
                onSelected: (_) => setState(() => _chairMode = true),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),

        // ── Topic / page input ───────────────────────────────────────────
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _topicCtrl,
                textInputAction: TextInputAction.search,
                onSubmitted: _submitTopic,
                decoration: InputDecoration(
                  hintText:
                      _chairMode
                          ? 'Topic you are chairing (e.g. Acceptance)…'
                          : 'Topic or page (e.g. Big Book p. 417, Fear)…',
                  filled: true,
                  fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppSpacing.radius),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            IconButton.filled(
              icon: const Icon(Icons.arrow_forward),
              tooltip: _chairMode ? 'Prep meeting' : 'Open Meeting Card',
              onPressed: () => _submitTopic(_topicCtrl.text),
            ),
          ],
        ),
        if (_chairMode) ...[
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.auto_awesome_outlined, size: 16),
              label: const Text('Pick a topic for me'),
              onPressed: () {
                HapticFeedback.selectionClick();
                Navigator.of(context).pop(
                  const MeetingCompanionChoice(
                    kind: 'chair',
                    topic: 'Meeting chair prep',
                    prompt:
                        'I am chairing a recovery meeting shortly and need a '
                        'strong topic. Pick one grounded in today’s Daily '
                        'Reflection or a classic recovery theme, and give me '
                        '2–3 short verified readings with exact page numbers, '
                        'a brief opening framing, and 3 discussion questions '
                        'for the room.',
                  ),
                );
              },
            ),
          ),
        ],

        // ── Quick topic chips ────────────────────────────────────────────
        const SizedBox(height: AppSpacing.md),
        SectionHeader(
          _chairMode ? 'Chair a meeting on…' : 'Common meeting topics',
        ),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: [
            for (final topic in kMeetingTopics)
              ActionChip(
                label: Text(topic, style: theme.textTheme.bodySmall),
                onPressed: () => _submitTopic(topic),
              ),
          ],
        ),
      ],
    );
  }
}
