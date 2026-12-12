import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:sobriety_copilot_mobile/data/models/study_models.dart';
import 'package:sobriety_copilot_mobile/providers.dart';
import 'package:sobriety_copilot_mobile/theme/tokens.dart';
import 'package:sobriety_copilot_mobile/widgets.dart';

/// Modal sheet to self-form a new 12-Step Book Study group.
///
/// Accepts optional initial filter values so users who filtered for a specific
/// combination (e.g., Women's study + Big Book + Portland area + custom tags)
/// can launch a matching group in one tap.
class CreateStudyGroupSheet extends ConsumerStatefulWidget {
  final String initialSexFocus;
  final String initialFormat;
  final String initialBookFocus;
  final String initialFellowship;
  final List<String> initialAttributes;
  final String initialAreaLabel;
  final double? initialLat;
  final double? initialLng;
  final String? creatorDisplayName;
  final bool? creatorWillingToMentor;

  const CreateStudyGroupSheet({
    super.key,
    this.initialSexFocus = 'all',
    this.initialFormat = 'online',
    this.initialBookFocus = 'big-book',
    this.initialFellowship = 'any',
    this.initialAttributes = const [],
    this.initialAreaLabel = '',
    this.initialLat,
    this.initialLng,
    this.creatorDisplayName,
    this.creatorWillingToMentor,
  });

  @override
  ConsumerState<CreateStudyGroupSheet> createState() =>
      _CreateStudyGroupSheetState();
}

class _CreateStudyGroupSheetState extends ConsumerState<CreateStudyGroupSheet> {
  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _readingCtrl = TextEditingController();
  final _cadenceCtrl = TextEditingController();
  final _linkCtrl = TextEditingController();
  final _areaCtrl = TextEditingController();
  final _customAttrCtrl = TextEditingController();
  final _displayNameCtrl = TextEditingController();

  late String _bookFocus;
  late String _sexFocus;
  late String _fellowship;
  late String _studyFormat;
  late Set<String> _attributes;
  int _maxMembers = 6;
  bool _willingToMentor = false;

  double? _lat;
  double? _lng;
  String _areaLabel = '';

  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _bookFocus = kStudyBooks.any((b) => b.id == widget.initialBookFocus)
        ? widget.initialBookFocus
        : 'big-book';
    _sexFocus = kStudyGroupSexFocusOptions
            .any((s) => s.id == widget.initialSexFocus)
        ? widget.initialSexFocus
        : 'all';
    _fellowship = kStudyFellowships.any((f) => f.id == widget.initialFellowship)
        ? widget.initialFellowship
        : 'any';
    _studyFormat =
        kStudyGroupFormatOptions.any((f) => f.id == widget.initialFormat)
            ? widget.initialFormat
            : 'online';
    _attributes = widget.initialAttributes.toSet();
    _lat = widget.initialLat;
    _lng = widget.initialLng;
    _areaLabel = widget.initialAreaLabel;
    if (_areaLabel.isNotEmpty) {
      _areaCtrl.text = _areaLabel;
    }
    if (widget.creatorDisplayName != null &&
        widget.creatorDisplayName!.trim().isNotEmpty) {
      _displayNameCtrl.text = widget.creatorDisplayName!.trim();
    }
    _willingToMentor = widget.creatorWillingToMentor ?? false;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _readingCtrl.dispose();
    _cadenceCtrl.dispose();
    _linkCtrl.dispose();
    _areaCtrl.dispose();
    _customAttrCtrl.dispose();
    _displayNameCtrl.dispose();
    super.dispose();
  }

  void _addCustomAttribute() {
    final raw = _customAttrCtrl.text.trim().toLowerCase();
    if (raw.isEmpty) return;
    final slug = raw
        .replaceAll(RegExp(r'[^a-z0-9+\-\s]'), '')
        .replaceAll(RegExp(r'\s+'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (slug.isEmpty) return;
    setState(() {
      if (_attributes.length < 10) {
        _attributes.add(slug.length > 32 ? slug.substring(0, 32) : slug);
      }
      _customAttrCtrl.clear();
    });
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    if (title.length < 3) {
      setState(() => _error = 'Please enter a group name (at least 3 characters).');
      return;
    }
    if (widget.creatorDisplayName == null &&
        _displayNameCtrl.text.trim().length < 2) {
      setState(
        () => _error =
            'Please enter a first name or anonymous handle (at least 2 characters).',
      );
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final repo = ref.read(studyRepositoryProvider);
      final areaText = _areaCtrl.text.trim();
      final changedArea = areaText != _areaLabel;
      final group = await repo.createGroup(
        title: title,
        description: _descCtrl.text.trim(),
        bookFocus: _bookFocus,
        currentReading: _readingCtrl.text.trim(),
        sexFocus: _sexFocus,
        fellowship: _fellowship,
        studyFormat: _studyFormat,
        cadence: _cadenceCtrl.text.trim(),
        meetingLink: _linkCtrl.text.trim(),
        attributes: _attributes.toList(),
        maxMembers: _maxMembers,
        areaLabel: changedArea ? '' : _areaLabel,
        locationQuery: changedArea && areaText.isNotEmpty ? areaText : null,
        lat: changedArea ? null : _lat,
        lng: changedArea ? null : _lng,
        creatorDisplayName: _displayNameCtrl.text.trim().isNotEmpty
            ? _displayNameCtrl.text.trim()
            : widget.creatorDisplayName,
        creatorWillingToMentor: _willingToMentor,
      );
      if (mounted) {
        Navigator.of(context).pop(group);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final allAttrs = <String>{
      ...kCuratedStudyAttributes.map((a) => a.id),
      ..._attributes,
    };

    return AppSheet(
      header: const SheetHeader(
        icon: AppIcons.stepStudy,
        title: 'Start a study group',
        subtitle: 'Peer book study · self-forming & anonymous',
      ),
      footer: Container(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(top: BorderSide(color: cs.outlineVariant)),
        ),
        child: FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check),
          label: Text(_submitting ? 'Creating…' : 'Create study group'),
        ),
      ),
      children: [
        const NoticeCard(
          icon: Icons.menu_book_outlined,
          tone: AppTone.info,
          child: Text(
            'Self-forming book study groups are for reading the literature '
            'and sharing experience together — not sponsorship.',
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: AppSpacing.md),
          NoticeCard(
            icon: Icons.error_outline,
            tone: AppTone.danger,
            child: Text(_error!),
          ),
        ],
        if (widget.creatorDisplayName == null) ...[
          const SectionHeader('Your anonymous handle'),
          TextField(
            controller: _displayNameCtrl,
            maxLength: 40,
            decoration: const InputDecoration(
              labelText: 'First name or handle',
              hintText: 'e.g., Alex M. or QuietReader',
              helperText: 'Keep your anonymity — no full names required.',
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Willing to study the 12 steps with someone newer'),
            subtitle: const Text(
              'Marks you as a Study Mentor in this group (peer study, not sponsorship).',
            ),
            value: _willingToMentor,
            onChanged: (v) => setState(() => _willingToMentor = v),
          ),
        ],
        const SectionHeader('Group basics'),
        TextField(
          controller: _titleCtrl,
          maxLength: 80,
          decoration: const InputDecoration(
            labelText: 'Group name',
            hintText: 'e.g., Sunday Morning Big Book Readers',
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: _descCtrl,
          maxLines: 3,
          maxLength: 600,
          decoration: const InputDecoration(
            labelText: 'How you want to study (optional)',
            hintText:
                'e.g., Read 5 pages each week, highlight what resonates, share experience.',
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        DropdownButtonFormField<String>(
          initialValue: _bookFocus,
          decoration: const InputDecoration(labelText: 'Primary literature'),
          items: [
            for (final b in kStudyBooks)
              DropdownMenuItem(value: b.id, child: Text(b.label)),
          ],
          onChanged: (v) {
            if (v != null) setState(() => _bookFocus = v);
          },
        ),
        const SizedBox(height: AppSpacing.md),
        TextField(
          controller: _readingCtrl,
          maxLength: 120,
          decoration: const InputDecoration(
            labelText: 'Starting chapter or step (optional)',
            hintText: 'e.g., Chapter 1 — Bill’s Story, or Steps 1–3',
          ),
        ),
        const SectionHeader('Who & how you study'),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final opt in kStudyGroupSexFocusOptions)
              AppChip(
                label: opt.label,
                active: _sexFocus == opt.id,
                onTap: () => setState(() => _sexFocus = opt.id),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final opt in kStudyGroupFormatOptions)
              AppChip(
                label: opt.label,
                active: _studyFormat == opt.id,
                onTap: () => setState(() => _studyFormat = opt.id),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        DropdownButtonFormField<String>(
          initialValue: _fellowship,
          decoration: const InputDecoration(labelText: 'Fellowship focus'),
          items: [
            for (final f in kStudyFellowships)
              DropdownMenuItem(value: f.id, child: Text(f.label)),
          ],
          onChanged: (v) {
            if (v != null) setState(() => _fellowship = v);
          },
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Expanded(
              child: Text(
                'Group size cap: $_maxMembers study partners',
                style: theme.textTheme.bodyMedium,
              ),
            ),
            IconButton(
              tooltip: 'Decrease max members',
              onPressed: _maxMembers > 2
                  ? () => setState(() => _maxMembers--)
                  : null,
              icon: const Icon(Icons.remove_circle_outline),
            ),
            IconButton(
              tooltip: 'Increase max members',
              onPressed: _maxMembers < 20
                  ? () => setState(() => _maxMembers++)
                  : null,
              icon: const Icon(Icons.add_circle_outline),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: _cadenceCtrl,
          maxLength: 120,
          decoration: const InputDecoration(
            labelText: 'Rhythm or schedule (optional)',
            hintText: 'e.g., Wednesdays 7pm ET or Async weekly notes',
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: _linkCtrl,
          maxLength: 300,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'Video / call link (optional, members-only)',
            hintText: 'https://…',
            helperText: 'Only visible to people who have joined this group.',
          ),
        ),
        const SectionHeader('Approximate area (optional)'),
        TextField(
          controller: _areaCtrl,
          decoration: const InputDecoration(
            labelText: 'City or region',
            hintText: 'e.g., Portland, OR (leave blank for online anywhere)',
            helperText:
                'Snapped to a ~15–20 mile regional grid. Exact location is never saved.',
          ),
        ),
        const SectionHeader('Self-described attributes'),
        Text(
          'Add tags to help similar study partners discover this group.',
          style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final slug in allAttrs)
              AppChip(
                label: formatAttributeSlug(slug),
                active: _attributes.contains(slug),
                onTap: () {
                  setState(() {
                    if (_attributes.contains(slug)) {
                      _attributes.remove(slug);
                    } else if (_attributes.length < 10) {
                      _attributes.add(slug);
                    }
                  });
                },
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _customAttrCtrl,
                decoration: const InputDecoration(
                  labelText: 'Add a custom attribute',
                  hintText: 'e.g., night-shift, artists, healthcare',
                ),
                onSubmitted: (_) => _addCustomAttribute(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            FilledButton.tonal(
              onPressed: _addCustomAttribute,
              child: const Text('Add'),
            ),
          ],
        ),
      ],
    );
  }
}
