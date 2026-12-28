// FR11 Wave C — MemorySheet: the on-device personal-memory manager.
//
// Mirrors the style of sheets/settings_sheet.dart: SafeArea(top:false) inside
// a DraggableScrollableSheet (showAppSheet-compatible), SectionHeader
// dividers, theme tokens, ListTile rows, HapticFeedback.selectionClick on
// every action, simple confirm dialogs. All mutations funnel through
// personalMemoryProvider methods; the toggle is the only other provider
// touched (memoryEnabledProvider).
//
// Privacy posture (matches FR11): memory is stored only on this device and
// travels ONLY inside the prompt (client_context / "About this person").
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:sobriety_copilot_mobile/features/personal_memory/memory_snapshot.dart';
import 'package:sobriety_copilot_mobile/features/personal_memory/personal_memory.dart';
import 'package:sobriety_copilot_mobile/providers.dart';
import 'package:sobriety_copilot_mobile/theme/tokens.dart';
import 'package:sobriety_copilot_mobile/widgets.dart';

/// Relative-ago caption for a fact/thread timestamp, minute resolution.
String agoFor(DateTime d) {
  final diff = DateTime.now().difference(d);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 30) return '${diff.inDays}d ago';
  return '${(diff.inDays / 30).truncate()}mo ago';
}

/// FR11.1 'Remember this': shared single-field edit dialog, mirroring the
/// MemorySheet `_prompt` visual language (AlertDialog + TextField + Cancel /
/// FilledButton Save) but with the memory-specific helper caption and a
/// Save that stays disabled while the text is blank/whitespace.
///
/// Returns the trimmed text on Save, null on Cancel/dismiss. The CALLER owns
/// all memory mutations — the dialog only gathers and validates text.
/// FR11.2 "Remember this" edit dialog. [suggester], when provided, runs
/// concurrently with the dialog open: while it works the field shows a
/// "Reading the conversation…" hint with a spinner; when it lands the field
/// is prefilled with the proposed fact (skipping null/empty suggestions).
/// The user can edit the suggestion freely or type from scratch either way.
Future<String?> promptRememberFact(
  BuildContext context, {
  required String prefilled,
  Future<String?> Function()? suggester,
}) {
  final controller = TextEditingController(text: prefilled);
  bool saveEnabled = prefilled.trim().isNotEmpty;
  bool suggesting = suggester != null;
  return showDialog<String>(
    context: context,
    builder:
        (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            if (suggesting) {
              () async {
                String? suggestion;
                try {
                  suggestion = await suggester!();
                } catch (_) {
                  suggestion = null; // suggestion is best-effort only
                }
                if (!dialogContext.mounted) return;
                setDialogState(() {
                  suggesting = false;
                  if (suggestion != null &&
                      suggestion.trim().isNotEmpty &&
                      controller.text.trim().isEmpty) {
                    controller.text = suggestion.trim();
                    saveEnabled = true;
                  }
                });
              }();
            }
            return AlertDialog(
              title: const Text('Remember this'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: controller,
                    autofocus: true,
                    maxLines: 3,
                    minLines: 1,
                    onChanged: (v) {
                      final enabled = v.trim().isNotEmpty;
                      if (enabled != saveEnabled) {
                        setDialogState(() => saveEnabled = enabled);
                      }
                    },
                    onSubmitted:
                        (v) => Navigator.of(dialogContext).pop(v.trim()),
                    decoration: InputDecoration(
                      labelText: 'What should Copilot remember?',
                      hintText: suggesting ? 'Reading the conversation…' : null,
                      suffixIcon: suggesting
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    suggesting
                        ? 'Copilot is reading this conversation for something '
                            'worth remembering. You can also type it yourself.'
                        : 'Saved on this device. Copilot will use it as context '
                            'in future chats.',
                    style: Theme.of(
                      dialogContext,
                    ).textTheme.bodySmall?.copyWith(
                      color:
                          Theme.of(dialogContext).colorScheme.onSurfaceVariant,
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
                      saveEnabled
                          ? () => Navigator.of(
                            dialogContext,
                          ).pop(controller.text.trim())
                          : null,
                  child: const Text('Save'),
                ),
              ],
            );
          },
        ),
  );
}

class _PromptResult {
  final String? value;
  final bool removed;

  const _PromptResult.saved(String this.value) : removed = false;
  const _PromptResult.removed()
    : value = null,
      removed = true;
}

class _UndoEntry {
  final String label;
  final Future<void> Function() onUndo;

  const _UndoEntry({required this.label, required this.onUndo});
}

/// FR11 — the personal-memory management bottom sheet.
class MemorySheet extends ConsumerStatefulWidget {
  const MemorySheet({super.key});

  @override
  ConsumerState<MemorySheet> createState() => _MemorySheetState();
}

class _MemorySheetState extends ConsumerState<MemorySheet> {
  _UndoEntry? _undo;
  Timer? _undoTimer;

  @override
  void dispose() {
    _undoTimer?.cancel();
    super.dispose();
  }

  void _showUndo(String label, Future<void> Function() onUndo) {
    _undoTimer?.cancel();
    if (!mounted) return;
    setState(() => _undo = _UndoEntry(label: label, onUndo: onUndo));
    _undoTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => _undo = null);
    });
  }

  void _dismissUndo() {
    _undoTimer?.cancel();
    if (mounted) setState(() => _undo = null);
  }

  // ── Shared dialog helper for a single-field edit ──────────────────────────
  static Future<_PromptResult?> _prompt(
    BuildContext context, {
    required String title,
    required String label,
    String initial = '',
    bool multiline = false,
    String? removeLabel,
  }) async {
    final controller = TextEditingController(text: initial);
    try {
      return await showDialog<_PromptResult>(
        context: context,
        builder:
            (dialogContext) => AlertDialog(
              title: Text(title),
              content: TextField(
                controller: controller,
                autofocus: true,
                minLines: 1,
                maxLines: multiline ? 4 : 1,
                decoration: InputDecoration(labelText: label),
                onSubmitted:
                    multiline
                        ? null
                        : (v) => Navigator.of(
                          dialogContext,
                        ).pop(_PromptResult.saved(v.trim())),
              ),
              actions: [
                if (removeLabel != null)
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: Theme.of(dialogContext).colorScheme.error,
                    ),
                    onPressed:
                        () => Navigator.of(
                          dialogContext,
                        ).pop(const _PromptResult.removed()),
                    child: Text(removeLabel),
                  ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(null),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed:
                      () => Navigator.of(
                        dialogContext,
                      ).pop(_PromptResult.saved(controller.text.trim())),
                  child: const Text('Save'),
                ),
              ],
            ),
      );
    } finally {
      controller.dispose();
    }
  }

  Future<void> _deleteFact(MemoryFact f) async {
    HapticFeedback.selectionClick();
    final facts = ref.read(personalMemoryProvider).facts;
    final index = facts.indexWhere((x) => x.id == f.id);
    final notifier = ref.read(personalMemoryProvider.notifier);
    await notifier.removeFact(f.id);
    _showUndo(
      'Removed memory',
      () => notifier.restoreFact(f, index: index < 0 ? null : index),
    );
  }

  Future<void> _deleteThread(MemoryThread t) async {
    HapticFeedback.selectionClick();
    final notifier = ref.read(personalMemoryProvider.notifier);
    await notifier.removeThread(t.id);
    _showUndo('Removed topic', () => notifier.restoreThread(t));
  }

  Future<void> _confirm(
    BuildContext context, {
    required String title,
    required String body,
    required Future<void> Function() onConfirm,
  }) {
    return showDialog<void>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: Text(title),
            content: Text(body),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              // Every caller forgets data, so confirm reads as destructive.
              FilledButton(
                style: destructiveButtonStyle(dialogContext),
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  onConfirm();
                },
                child: const Text('Confirm'),
              ),
            ],
          ),
    );
  }

  /// Resume flow: pop the sheet AND seed a NEW chat that carries the thread.
  void _resumeThread(BuildContext sheetContext, WidgetRef ref, MemoryThread t) {
    HapticFeedback.selectionClick();
    final notifier = ref.read(chatNotifierProvider.notifier);
    notifier.startNew();
    notifier.resumeThread(t);
    // Fire and forget: the notifier folds the SSE stream into its own state.
    // Never awaited from inside a modal pop (`pop` returns immediately).
    ref
        .read(chatNotifierProvider.notifier)
        .sendMessage(
          resumePromptFor(
            ThreadRef(
              title: t.title,
              lastDetail: t.lastDetail,
              updatedAt: t.updatedAt,
              resolved: t.resolved,
            ),
          ),
        );
    Navigator.of(sheetContext).pop();
  }

  @override
  Widget build(BuildContext context) {
    final memory = ref.watch(personalMemoryProvider);
    final memoryEnabled = ref.watch(memoryEnabledProvider);
    final memoryNotifier = ref.read(personalMemoryProvider.notifier);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final openThreads =
        memory.threads.where((t) => !t.resolved).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final resolvedThreads =
        memory.threads.where((t) => t.resolved).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

    final undo = _undo;
    return AppSheet(
      footer:
          undo == null
              ? null
              : _UndoBar(
                label: undo.label,
                onUndo: () async {
                  HapticFeedback.selectionClick();
                  _dismissUndo();
                  await undo.onUndo();
                },
                onDismiss: _dismissUndo,
              ),
      header: SheetHeader(
        icon: AppIcons.memory,
        title: 'What Copilot knows about me',
        subtitle: 'Stored only on this device. Sent with your messages as '
            'context; never saved by the server.',
        titleMaxLines: 2,
        // The master toggle gets its own labeled row: squeezed in beside the
        // title it truncated the privacy note on phones.
        bottom: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.sm,
            AppSpacing.xs,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Remember things about me',
                  style: theme.textTheme.bodyLarge,
                ),
              ),
              Switch(
                value: memoryEnabled,
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  ref.read(memoryEnabledProvider.notifier).setEnabled(v);
                },
              ),
            ],
          ),
        ),
      ),
      children: [
        // ── b. PROFILE ────────────────────────────────────────
        const SectionHeader('Profile'),
        _ProfileRowTile(
          icon: Icons.person_outline,
          label: 'Sponsor',
          value: memory.profile.sponsor,
          onEdit: () async {
            HapticFeedback.selectionClick();
            final current = memory.profile.sponsor ?? '';
            final res = await _prompt(
              context,
              title: 'Sponsor',
              label: 'Who is it?',
              initial: current,
              removeLabel: current.trim().isNotEmpty ? 'Clear' : null,
            );
            if (res == null) return;
            await memoryNotifier.updateProfile(
              sponsor: res.removed ? '' : res.value,
            );
          },
        ),
        _ProfileRowTile(
          icon: Icons.groups_outlined,
          label: 'Home group',
          value: memory.profile.homeGroup,
          onEdit: () async {
            HapticFeedback.selectionClick();
            final current = memory.profile.homeGroup ?? '';
            final res = await _prompt(
              context,
              title: 'Home group',
              label: 'Which group is home?',
              initial: current,
              removeLabel: current.trim().isNotEmpty ? 'Clear' : null,
            );
            if (res == null) return;
            await memoryNotifier.updateProfile(
              homeGroup: res.removed ? '' : res.value,
            );
          },
        ),
        _ProfileRowTile(
          icon: Icons.flag_outlined,
          label: 'Goal',
          value: memory.profile.goal,
          onEdit: () async {
            HapticFeedback.selectionClick();
            final current = memory.profile.goal ?? '';
            final res = await _prompt(
              context,
              title: 'Goal',
              label: 'What are you working toward?',
              initial: current,
              removeLabel: current.trim().isNotEmpty ? 'Clear' : null,
            );
            if (res == null) return;
            await memoryNotifier.updateProfile(
              goal: res.removed ? '' : res.value,
            );
          },
        ),
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.sm),
          child: _TriggerChips(
            triggers: memory.profile.triggers,
            onAdd: () async {
              HapticFeedback.selectionClick();
              final res = await _prompt(
                context,
                title: 'Add a trigger',
                label: 'What situations are risky for you?',
              );
              final v = res?.value;
              if (v != null && v.isNotEmpty) {
                await memoryNotifier.updateProfile(
                  triggers: [...memory.profile.triggers, v],
                );
              }
            },
            onDelete: (i) async {
              HapticFeedback.selectionClick();
              final next = List<String>.of(memory.profile.triggers)
                ..removeAt(i);
              await memoryNotifier.updateProfile(triggers: next);
            },
          ),
        ),

        // ── c. FACTS ──────────────────────────────────────────
        const SectionHeader('Things Copilot remembers'),
        if (memory.facts.isEmpty)
          _EmptyHint(
            text:
                'Nothing yet. After a few conversations, '
                'Copilot will start remembering durable things '
                'here.',
          )
        else
          ...memory.facts.reversed.map(
            (f) => _FactRow(
              fact: f,
              onEdit: () async {
                HapticFeedback.selectionClick();
                final res = await _prompt(
                  context,
                  title: 'Edit memory',
                  label: 'How should this read?',
                  initial: f.text,
                  multiline: true,
                  removeLabel: 'Delete',
                );
                if (res == null) return;
                if (res.removed || (res.value ?? '').isEmpty) {
                  await _deleteFact(f);
                  return;
                }
                final v = res.value!;
                if (v == f.text) return;
                // Edit = replace (remove + re-add keeps the
                // dedupe constraint intact).
                await memoryNotifier.removeFact(f.id);
                await memoryNotifier.addFact(
                  v,
                  f.sourceConversationId,
                );
              },
              onDelete: () => _deleteFact(f),
            ),
          ),

        // ── d. THREADS ────────────────────────────────────────
        const SectionHeader('Open topics'),
        if (openThreads.isEmpty)
          _EmptyHint(text: 'No open topics right now.')
        else
          ...openThreads.map(
            (t) => _ThreadCard(
              thread: t,
              onResume: () => _resumeThread(context, ref, t),
              onMarkHandled: () async {
                HapticFeedback.selectionClick();
                await memoryNotifier.resolveThread(t.id);
              },
              onDelete: () => _deleteThread(t),
            ),
          ),
        if (resolvedThreads.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              'Handled',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            childrenPadding: const EdgeInsets.only(
              bottom: AppSpacing.sm,
            ),
            children: [
              for (final t in resolvedThreads)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: const Icon(
                    Icons.check_circle_outline,
                    size: 20,
                  ),
                  title: Text(t.title),
                  subtitle:
                      t.lastDetail.isEmpty
                          ? null
                          : Text(t.lastDetail),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        agoFor(t.updatedAt),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        tooltip: 'Delete',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _deleteThread(t),
                      ),
                    ],
                  ),
                ),
            ],
          ),

        // ── e. DANGER ─────────────────────────────────────────
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: TextButton(
            onPressed: () {
              HapticFeedback.selectionClick();
              _confirm(
                context,
                title: 'Forget everything?',
                body:
                    'This erases everything Copilot remembers '
                    'about you on this device.',
                onConfirm: () async {
                  await memoryNotifier.forgetAll();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Personal memory erased from this '
                          'device.',
                        ),
                      ),
                    );
                  }
                },
              );
            },
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Forget everything'),
          ),
        ),
      ],
    );
  }
}

/// Tap-to-edit profile row; shows a muted "(not set)" placeholder when unset.
class _ProfileRowTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? value;
  final Future<void> Function() onEdit;

  const _ProfileRowTile({
    required this.icon,
    required this.label,
    required this.value,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final hasValue = value != null && value!.trim().isNotEmpty;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: cs.onSurfaceVariant),
      title: Text(
        hasValue ? value! : '$label (not set)',
        style: theme.textTheme.bodyMedium?.copyWith(
          color: hasValue ? null : cs.onSurfaceVariant,
        ),
      ),
      subtitle: Text(label, style: theme.textTheme.bodySmall),
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: onEdit,
    );
  }
}

/// Triggers as InputChips (delete 'x') + an "Add trigger" chip.
class _TriggerChips extends StatelessWidget {
  final List<String> triggers;
  final Future<void> Function() onAdd;
  final void Function(int index) onDelete;

  const _TriggerChips({
    required this.triggers,
    required this.onAdd,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: [
        for (var i = 0; i < triggers.length; i++)
          InputChip(
            label: Text(triggers[i]),
            onDeleted: () => onDelete(i),
            deleteIconColor: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ActionChip(
          avatar: const Icon(Icons.add, size: 16),
          label: const Text('Add trigger'),
          onPressed: onAdd,
        ),
      ],
    );
  }
}

/// A single fact row: text + created-ago caption, tap or pencil to edit,
/// trash icon (or long-press) for 1-tap delete with inline Undo.
class _FactRow extends StatelessWidget {
  final MemoryFact fact;
  final Future<void> Function() onEdit;
  final Future<void> Function() onDelete;

  const _FactRow({
    required this.fact,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(fact.text),
      subtitle: Text(agoFor(fact.createdAt), style: theme.textTheme.bodySmall),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 20),
            tooltip: 'Edit',
            visualDensity: VisualDensity.compact,
            onPressed: onEdit,
          ),
          IconButton(
            icon: Icon(Icons.delete_outline, size: 20, color: cs.onSurfaceVariant),
            tooltip: 'Delete',
            visualDensity: VisualDensity.compact,
            onPressed: onDelete,
          ),
        ],
      ),
      onTap: onEdit,
      onLongPress: onDelete,
    );
  }
}

/// Pinned in-sheet undo bar shown right after a 1-tap delete, so it is always
/// visible above the modal sheet (unlike a SnackBar behind the sheet).
class _UndoBar extends StatelessWidget {
  final String label;
  final Future<void> Function() onUndo;
  final VoidCallback onDismiss;

  const _UndoBar({
    required this.label,
    required this.onUndo,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.xs,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: cs.inverseSurface,
        borderRadius: BorderRadius.circular(AppSpacing.radius),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: cs.onInverseSurface,
              ),
            ),
          ),
          TextButton(
            onPressed: onUndo,
            style: TextButton.styleFrom(
              foregroundColor: cs.inversePrimary,
              visualDensity: VisualDensity.compact,
            ),
            child: const Text('Undo'),
          ),
          IconButton(
            icon: Icon(Icons.close, size: 18, color: cs.onInverseSurface),
            tooltip: 'Dismiss',
            visualDensity: VisualDensity.compact,
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

/// An open thread card: bold title, muted last detail, relative age;
/// tap -> resume; 'Mark handled' and delete actions per card.
class _ThreadCard extends StatelessWidget {
  final MemoryThread thread;
  final VoidCallback onResume;
  final Future<void> Function() onMarkHandled;
  final Future<void> Function() onDelete;

  const _ThreadCard({
    required this.thread,
    required this.onResume,
    required this.onMarkHandled,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: InkWell(
        onTap: onResume,
        borderRadius: BorderRadius.circular(AppSpacing.radius),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.history, size: 20),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      thread.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    agoFor(thread.updatedAt),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (thread.lastDetail.trim().isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  thread.lastDetail,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: onMarkHandled,
                    child: Text(
                      'Mark handled',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                    tooltip: 'Delete',
                    visualDensity: VisualDensity.compact,
                    onPressed: onDelete,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The empty-facts explanatory copy.
class _EmptyHint extends StatelessWidget {
  final String text;
  const _EmptyHint({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontStyle: FontStyle.italic,
        ),
      ),
    );
  }
}
