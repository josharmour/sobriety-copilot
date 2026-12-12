import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:sobriety_copilot_mobile/data/models/study_models.dart';
import 'package:sobriety_copilot_mobile/providers.dart';
import 'package:sobriety_copilot_mobile/theme/tokens.dart';
import 'package:sobriety_copilot_mobile/widgets.dart';

/// Detail view for a self-forming 12-Step Book Study group.
///
/// Shows members (highlighting Study Mentors), coarse area & attributes,
/// join/leave actions, organizer reading-progress edits, member-only meeting
/// link, and a shared book-study notes board with optional passage references.
class StudyGroupDetailSheet extends ConsumerStatefulWidget {
  final String groupId;
  final StudyGroup? initialGroup;
  final String? defaultDisplayName;
  final double? originLat;
  final double? originLng;
  final ValueChanged<String>? onAskCopilot;
  final VoidCallback? onHidden;

  const StudyGroupDetailSheet({
    super.key,
    required this.groupId,
    this.initialGroup,
    this.defaultDisplayName,
    this.originLat,
    this.originLng,
    this.onAskCopilot,
    this.onHidden,
  });

  @override
  ConsumerState<StudyGroupDetailSheet> createState() =>
      _StudyGroupDetailSheetState();
}

class _StudyGroupDetailSheetState extends ConsumerState<StudyGroupDetailSheet> {
  StudyGroup? _group;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  final _noteBodyCtrl = TextEditingController();
  final _passageRefCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _group = widget.initialGroup;
    _load();
  }

  @override
  void dispose() {
    _noteBodyCtrl.dispose();
    _passageRefCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final grp = await ref.read(studyRepositoryProvider).getGroup(
            widget.groupId,
            lat: widget.originLat,
            lng: widget.originLng,
          );
      if (mounted) {
        setState(() {
          _group = grp;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<String?> _promptDisplayNameIfNeeded() async {
    if (widget.defaultDisplayName != null &&
        widget.defaultDisplayName!.trim().length >= 2) {
      return widget.defaultDisplayName!.trim();
    }
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose a study handle'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(
            labelText: 'First name or anonymous handle',
            hintText: 'e.g., Alex M. or QuietReader',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('Join group'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.length < 2) return null;
    return name;
  }

  Future<void> _join() async {
    final name = await _promptDisplayNameIfNeeded();
    if (name == null &&
        (widget.defaultDisplayName == null ||
            widget.defaultDisplayName!.trim().length < 2)) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final grp = await ref
          .read(studyRepositoryProvider)
          .joinGroup(widget.groupId, displayName: name);
      if (mounted) {
        setState(() {
          _group = grp;
          _busy = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _leave() async {
    final ok = await confirmDialog(
      context,
      title: 'Leave study group?',
      message:
          'You can rejoin later if the group still has open spots. If you are the last member, the group will be closed.',
      confirmLabel: 'Leave group',
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(studyRepositoryProvider).leaveGroup(widget.groupId);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _postNote() async {
    final body = _noteBodyCtrl.text.trim();
    if (body.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(studyRepositoryProvider).postMessage(
            widget.groupId,
            body: body,
            passageRef: _passageRefCtrl.text.trim(),
          );
      _noteBodyCtrl.clear();
      _passageRefCtrl.clear();
      await _load();
      if (mounted) setState(() => _busy = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _editGroupDetails() async {
    final g = _group;
    if (g == null) return;
    final readingCtrl = TextEditingController(text: g.currentReading);
    final cadenceCtrl = TextEditingController(text: g.cadence);
    final linkCtrl = TextEditingController(text: g.meetingLink);
    var isOpen = g.acceptingMembers;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Update study group'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: readingCtrl,
                  maxLength: 120,
                  decoration: const InputDecoration(
                    labelText: 'Current chapter / step',
                    hintText: 'e.g., Chapter 5 — How It Works',
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: cadenceCtrl,
                  maxLength: 120,
                  decoration: const InputDecoration(
                    labelText: 'Schedule / cadence',
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: linkCtrl,
                  maxLength: 300,
                  decoration: const InputDecoration(
                    labelText: 'Members-only meeting link',
                    hintText: 'https://…',
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Open to new study partners'),
                  value: isOpen,
                  onChanged: (v) => setDialogState(() => isOpen = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved == true && mounted) {
      setState(() => _busy = true);
      try {
        final updated = await ref.read(studyRepositoryProvider).updateGroup(
              g.id,
              currentReading: readingCtrl.text.trim(),
              cadence: cadenceCtrl.text.trim(),
              meetingLink: linkCtrl.text.trim(),
              isOpen: isOpen,
            );
        if (mounted) {
          setState(() {
            _group = updated;
            _busy = false;
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _busy = false;
            _error = e.toString().replaceFirst('Exception: ', '');
          });
        }
      }
    }
    readingCtrl.dispose();
    cadenceCtrl.dispose();
    linkCtrl.dispose();
  }

  Future<void> _reportGroup() async {
    final ctrl = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Report a concern'),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          maxLength: 500,
          decoration: const InputDecoration(
            labelText: 'What happened?',
            hintText: 'Briefly describe the safety or conduct concern.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('Submit report'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (reason == null || reason.length < 3 || !mounted) return;
    try {
      await ref.read(studyRepositoryProvider).reportConcern(
            targetType: 'group',
            targetId: widget.groupId,
            reason: reason,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Concern reported. Thank you.')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> _openMeetingLink(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final g = _group;

    return AppSheet(
      header: SheetHeader(
        icon: AppIcons.stepStudy,
        title: g?.title ?? 'Study group',
        subtitle: g == null
            ? null
            : '${studyLabelFor(kStudyBooks, g.bookFocus)}'
                '${g.currentReading.isNotEmpty ? ' · ${g.currentReading}' : ''}',
        actions: [
          if (g != null && g.isOrganizer)
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: 'Edit group details',
              onPressed: _busy ? null : _editGroupDetails,
            ),
          PopupMenuButton<String>(
            tooltip: 'More options',
            onSelected: (value) {
              if (value == 'refresh') _load();
              if (value == 'report') _reportGroup();
              if (value == 'hide') {
                widget.onHidden?.call();
                Navigator.of(context).pop(true);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'refresh', child: Text('Refresh')),
              PopupMenuItem(value: 'report', child: Text('Report concern')),
              PopupMenuItem(value: 'hide', child: Text('Hide this group')),
            ],
          ),
        ],
      ),
      children: [
        if (_error != null) ...[
          NoticeCard(
            icon: Icons.error_outline,
            tone: AppTone.danger,
            child: Text(_error!),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_loading && g == null)
          const Padding(
            padding: EdgeInsets.all(AppSpacing.xl),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (g != null) ...[
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              StatusTag(
                '${g.memberCount}/${g.maxMembers} partners',
                icon: Icons.people_outline,
                tone: AppTone.info,
              ),
              if (g.hasMentor)
                StatusTag(
                  g.mentorCount == 1
                      ? '1 study mentor'
                      : '${g.mentorCount} study mentors',
                  icon: Icons.volunteer_activism_outlined,
                  tone: AppTone.success,
                ),
              StatusTag(
                studyLabelFor(kStudyGroupSexFocusOptions, g.sexFocus),
                tone: AppTone.neutral,
              ),
              StatusTag(
                studyLabelFor(kStudyGroupFormatOptions, g.studyFormat),
                tone: AppTone.neutral,
              ),
              if (g.fellowship != 'any')
                StatusTag(
                  studyLabelFor(kStudyFellowships, g.fellowship),
                  tone: AppTone.neutral,
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (g.areaLabel.isNotEmpty || g.cadence.isNotEmpty)
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (g.areaLabel.isNotEmpty)
                      Row(
                        children: [
                          Icon(Icons.location_on_outlined,
                              size: 18, color: cs.primary),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              g.distanceBand != null
                                  ? '${g.areaLabel} · ${g.distanceBand}'
                                  : g.areaLabel,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                    if (g.areaLabel.isNotEmpty && g.cadence.isNotEmpty)
                      const SizedBox(height: AppSpacing.sm),
                    if (g.cadence.isNotEmpty)
                      Row(
                        children: [
                          Icon(Icons.schedule_outlined,
                              size: 18, color: cs.primary),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              g.cadence,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          if (g.description.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            Text(g.description, style: theme.textTheme.bodyMedium),
          ],
          if (g.attributes.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: [
                for (final attr in g.attributes)
                  StatusTag(formatAttributeSlug(attr)),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              if (!g.isMember)
                Expanded(
                  child: FilledButton.icon(
                    onPressed: (_busy || !g.isOpen) ? null : _join,
                    icon: const Icon(Icons.group_add_outlined),
                    label: Text(g.isOpen ? 'Join study group' : 'Group full'),
                  ),
                )
              else
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _leave,
                    icon: const Icon(Icons.logout),
                    label: const Text('Leave group'),
                  ),
                ),
              if (widget.onAskCopilot != null) ...[
                const SizedBox(width: AppSpacing.sm),
                FilledButton.tonalIcon(
                  onPressed: () {
                    final bookName = studyLabelFor(kStudyBooks, g.bookFocus);
                    final topic = g.currentReading.isNotEmpty
                        ? '${g.currentReading} in $bookName'
                        : bookName;
                    Navigator.of(context).pop();
                    widget.onAskCopilot!(
                      'Give us 3 thoughtful book-study discussion questions for $topic.',
                    );
                  },
                  icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                  label: const Text('Study prompts'),
                ),
              ],
            ],
          ),
          if (g.isMember && g.meetingLink.isNotEmpty) ...[
            const SectionHeader('Meeting link (members only)'),
            Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: Icon(Icons.videocam_outlined, color: cs.primary),
                title: Text(
                  g.meetingLink,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Copy link',
                      icon: const Icon(Icons.copy_outlined),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: g.meetingLink));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Meeting link copied')),
                        );
                      },
                    ),
                    IconButton(
                      tooltip: 'Open link',
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () => _openMeetingLink(g.meetingLink),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SectionHeader('Study partners in this group'),
          for (final m in g.members)
            Card(
              margin: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            m.displayName,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (m.willingToMentor)
                          const StatusTag(
                            'Study Mentor',
                            icon: Icons.volunteer_activism_outlined,
                            tone: AppTone.success,
                          ),
                        if (m.role == 'organizer') ...[
                          const SizedBox(width: AppSpacing.xs),
                          const StatusTag('Organizer', tone: AppTone.info),
                        ],
                      ],
                    ),
                    if (m.areaLabel.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        m.areaLabel,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (m.attributes.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Wrap(
                        spacing: AppSpacing.xs,
                        runSpacing: AppSpacing.xs,
                        children: [
                          for (final attr in m.attributes)
                            StatusTag(formatAttributeSlug(attr)),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          const SectionHeader('Book study notes & experience'),
          if (!g.isMember)
            const NoticeCard(
              icon: Icons.lock_outline,
              tone: AppTone.neutral,
              child: Text(
                'Join this study group to read and share book-study notes and '
                'see any private meeting link.',
              ),
            )
          else ...[
            if (g.messages.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                child: Text(
                  'No study notes yet. Share a passage that stood out or propose your next reading.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final msg in g.messages)
                Card(
                  margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                  color: cs.surfaceContainerLow,
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                msg.authorName,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (msg.passageRef.isNotEmpty)
                              StatusTag(
                                msg.passageRef,
                                icon: AppIcons.source,
                                tone: AppTone.info,
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(msg.body, style: theme.textTheme.bodyMedium),
                      ],
                    ),
                  ),
                ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _passageRefCtrl,
              maxLength: 120,
              decoration: const InputDecoration(
                labelText: 'Passage / page reference (optional)',
                hintText: 'e.g., Big Book p. 62 or Step 4',
                counterText: '',
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _noteBodyCtrl,
              maxLines: 3,
              maxLength: 1500,
              decoration: const InputDecoration(
                labelText: 'Share a study reflection or note',
                hintText:
                    'What stood out to you in the reading? Share your experience…',
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _busy ? null : _postNote,
                icon: const Icon(Icons.send_outlined, size: 18),
                label: const Text('Post note'),
              ),
            ),
          ],
        ],
      ],
    );
  }
}
