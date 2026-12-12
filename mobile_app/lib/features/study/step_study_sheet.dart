import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import 'package:sobriety_copilot_mobile/data/models/study_models.dart';
import 'package:sobriety_copilot_mobile/features/study/create_study_group_sheet.dart';
import 'package:sobriety_copilot_mobile/features/study/study_group_detail_sheet.dart';
import 'package:sobriety_copilot_mobile/providers.dart';
import 'package:sobriety_copilot_mobile/theme/tokens.dart';
import 'package:sobriety_copilot_mobile/widgets.dart';

/// Main 12-Step Book Study sheet:
///   0. Study Groups — filter & join self-forming book study groups, or start one
///   1. Mentors & Partners — find people willing to study the 12 steps with
///      someone newer (Study Mentors) or compatible study partners
///   2. My Study — set up your Study Profile (including Mentor opt-in, coarse
///      area, sex, and self-described attributes), manage requests & your groups
class StepStudySheet extends ConsumerStatefulWidget {
  final int initialTab;
  final ValueChanged<String>? onAskCopilot;

  const StepStudySheet({
    super.key,
    this.initialTab = 0,
    this.onAskCopilot,
  });

  @override
  ConsumerState<StepStudySheet> createState() => _StepStudySheetState();
}

class _StepStudySheetState extends ConsumerState<StepStudySheet> {
  static const String _kHiddenGroupsKey = 'sc_study_hidden_groups_v1';
  static const String _kHiddenProfilesKey = 'sc_study_hidden_profiles_v1';

  late int _tab;

  // Shared discovery filters
  bool _filtersExpanded = false;
  final _areaSearchCtrl = TextEditingController();
  final _keywordCtrl = TextEditingController();
  final _customFilterAttrCtrl = TextEditingController();
  double? _originLat;
  double? _originLng;
  String _originLabel = '';
  int? _radiusMi = 50; // null = any distance
  bool _locating = false;

  String _sexFilter = 'any'; // any | all | women | men | non_binary
  String _formatFilter = 'all'; // all | online | in_person | hybrid
  String _bookFilter = 'all';
  String _fellowshipFilter = 'any';
  bool _hasMentorFilter = false;
  bool _openOnlyFilter = true;
  bool _mentorsOnlyFilter = true;
  final Set<String> _attrFilters = {};

  // Data state
  bool _loadingGroups = false;
  bool _loadingProfiles = false;
  bool _loadingMe = false;
  String? _error;

  List<StudyGroup> _groups = const [];
  List<StudyProfile> _profiles = const [];
  StudyMePayload? _me;
  Set<String> _hiddenGroupIds = {};
  Set<String> _hiddenProfileIds = {};

  // Profile editor controllers (My Study tab)
  final _profNameCtrl = TextEditingController();
  final _profAvailCtrl = TextEditingController();
  final _profBioCtrl = TextEditingController();
  final _profAreaCtrl = TextEditingController();
  final _profCustomAttrCtrl = TextEditingController();

  bool _profWillingMentor = false;
  bool _profSeekingPartner = true;
  bool _profIsListed = true;
  String _profSex = 'unspecified';
  String _profFellowship = 'any';
  String _profFormat = 'either';
  String _profStepFocus = 'any';
  Set<String> _profBooks = {'big-book'};
  Set<String> _profAttrs = {};
  String _profSavedAreaLabel = '';
  bool _profClearArea = false;
  bool _savingProfile = false;
  bool _profileHydrated = false;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab.clamp(0, 2);
    final prefs = ref.read(sharedPreferencesProvider);
    _hiddenGroupIds = (prefs.getStringList(_kHiddenGroupsKey) ?? const []).toSet();
    _hiddenProfileIds =
        (prefs.getStringList(_kHiddenProfilesKey) ?? const []).toSet();
    _refreshAll();
  }

  @override
  void dispose() {
    _areaSearchCtrl.dispose();
    _keywordCtrl.dispose();
    _customFilterAttrCtrl.dispose();
    _profNameCtrl.dispose();
    _profAvailCtrl.dispose();
    _profBioCtrl.dispose();
    _profAreaCtrl.dispose();
    _profCustomAttrCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      _loadMe(),
      _loadGroups(),
      _loadProfiles(),
    ]);
  }

  Future<void> _loadMe() async {
    setState(() => _loadingMe = true);
    try {
      final me = await ref.read(studyRepositoryProvider).getMe();
      if (!mounted) return;
      setState(() {
        _me = me;
        _loadingMe = false;
        if (me.profile != null && !_profileHydrated) {
          _hydrateProfileForm(me.profile!);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingMe = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _hydrateProfileForm(StudyProfile p) {
    _profileHydrated = true;
    _profNameCtrl.text = p.displayName;
    _profAvailCtrl.text = p.availability;
    _profBioCtrl.text = p.bio;
    _profAreaCtrl.text = p.areaLabel;
    _profSavedAreaLabel = p.areaLabel;
    _profClearArea = false;
    _profWillingMentor = p.willingToMentor;
    _profSeekingPartner = p.seekingPartner;
    _profIsListed = p.isListed;
    _profSex = p.sex;
    _profFellowship = p.fellowship;
    _profFormat = p.studyFormat;
    _profStepFocus = p.stepFocus;
    _profBooks = p.books.isEmpty ? {'big-book'} : p.books.toSet();
    _profAttrs = p.attributes.toSet();
  }

  Future<void> _loadGroups() async {
    setState(() {
      _loadingGroups = true;
      _error = null;
    });
    try {
      final list = await ref.read(studyRepositoryProvider).listGroups(
            sexFocus: _sexFilter == 'any' ? null : _sexFilter,
            fellowship: _fellowshipFilter == 'any' ? null : _fellowshipFilter,
            studyFormat: _formatFilter == 'all' ? null : _formatFilter,
            bookFocus: _bookFilter == 'all' ? null : _bookFilter,
            attributes: _attrFilters.isEmpty ? null : _attrFilters.toList(),
            hasMentor: _hasMentorFilter,
            openOnly: _openOnlyFilter,
            q: _keywordCtrl.text.trim().isEmpty ? null : _keywordCtrl.text.trim(),
            lat: _originLat,
            lng: _originLng,
            radiusMi: _originLat != null ? _radiusMi?.toDouble() : null,
          );
      if (!mounted) return;
      setState(() {
        _groups = list;
        _loadingGroups = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingGroups = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _loadProfiles() async {
    setState(() {
      _loadingProfiles = true;
      _error = null;
    });
    try {
      final sexParam = (_sexFilter == 'any' || _sexFilter == 'all')
          ? null
          : _sexFilter;
      final fmtParam = (_formatFilter == 'all' || _formatFilter == 'hybrid')
          ? null
          : _formatFilter;
      final list = await ref.read(studyRepositoryProvider).listProfiles(
            mentorsOnly: _mentorsOnlyFilter,
            sex: sexParam,
            fellowship: _fellowshipFilter == 'any' ? null : _fellowshipFilter,
            studyFormat: fmtParam,
            book: _bookFilter == 'all' ? null : _bookFilter,
            attributes: _attrFilters.isEmpty ? null : _attrFilters.toList(),
            q: _keywordCtrl.text.trim().isEmpty ? null : _keywordCtrl.text.trim(),
            lat: _originLat,
            lng: _originLng,
            radiusMi: _originLat != null ? _radiusMi?.toDouble() : null,
          );
      if (!mounted) return;
      setState(() {
        _profiles = list;
        _loadingProfiles = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingProfiles = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _applyAreaSearch() async {
    final q = _areaSearchCtrl.text.trim();
    if (q.isEmpty) {
      setState(() {
        _originLat = null;
        _originLng = null;
        _originLabel = '';
      });
      await Future.wait([_loadGroups(), _loadProfiles()]);
      return;
    }
    setState(() {
      _locating = true;
      _error = null;
    });
    try {
      final geo = await ref.read(meetingRepositoryProvider).geocode(q);
      if (!mounted) return;
      setState(() {
        _originLat = geo.lat;
        _originLng = geo.lng;
        _originLabel = geo.label.isNotEmpty ? geo.label : q;
        _locating = false;
      });
      await Future.wait([_loadGroups(), _loadProfiles()]);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _locating = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _useApproximateDeviceArea() async {
    setState(() {
      _locating = true;
      _error = null;
    });
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (!mounted) return;
        setState(() {
          _locating = false;
          _error =
              'Location permission was denied. You can enter a city or region instead.';
        });
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.low,
          timeLimit: Duration(seconds: 8),
        ),
      );
      if (!mounted) return;
      setState(() {
        // Coarsen immediately client-side as well (server enforces it too).
        _originLat = ((pos.latitude / 0.25).floor() + 0.5) * 0.25;
        _originLng = ((pos.longitude / 0.25).floor() + 0.5) * 0.25;
        _originLabel = 'Your approximate area';
        _areaSearchCtrl.text = _originLabel;
        _locating = false;
      });
      await Future.wait([_loadGroups(), _loadProfiles()]);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _locating = false;
        _error = 'Could not read device area. Try typing your city or region.';
      });
    }
  }

  void _clearAreaFilter() {
    setState(() {
      _originLat = null;
      _originLng = null;
      _originLabel = '';
      _areaSearchCtrl.clear();
    });
    unawaited(_loadGroups());
    unawaited(_loadProfiles());
  }

  int get _activeFilterCount {
    var n = 0;
    if (_originLat != null) n++;
    if (_sexFilter != 'any') n++;
    if (_formatFilter != 'all') n++;
    if (_bookFilter != 'all') n++;
    if (_fellowshipFilter != 'any') n++;
    if (_hasMentorFilter) n++;
    if (_attrFilters.isNotEmpty) n += _attrFilters.length;
    if (_keywordCtrl.text.trim().isNotEmpty) n++;
    return n;
  }

  void _clearAllFilters() {
    setState(() {
      _originLat = null;
      _originLng = null;
      _originLabel = '';
      _areaSearchCtrl.clear();
      _keywordCtrl.clear();
      _sexFilter = 'any';
      _formatFilter = 'all';
      _bookFilter = 'all';
      _fellowshipFilter = 'any';
      _hasMentorFilter = false;
      _openOnlyFilter = true;
      _attrFilters.clear();
    });
    unawaited(_loadGroups());
    unawaited(_loadProfiles());
  }

  void _addCustomFilterAttr() {
    final slug = _slugifyAttr(_customFilterAttrCtrl.text);
    if (slug.isEmpty) return;
    setState(() {
      _attrFilters.add(slug);
      _customFilterAttrCtrl.clear();
    });
    unawaited(_loadGroups());
    unawaited(_loadProfiles());
  }

  void _addCustomProfileAttr() {
    final slug = _slugifyAttr(_profCustomAttrCtrl.text);
    if (slug.isEmpty) return;
    setState(() {
      if (_profAttrs.length < 10) {
        _profAttrs.add(slug);
      }
      _profCustomAttrCtrl.clear();
    });
  }

  String _slugifyAttr(String raw) {
    final s = raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9+\-\s]'), '')
        .replaceAll(RegExp(r'\s+'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return s.length > 32 ? s.substring(0, 32) : s;
  }

  Future<void> _openCreateGroup({bool prefillFromFilters = false}) async {
    final prof = _me?.profile;
    final created = await showAppSheet<StudyGroup>(
      context,
      CreateStudyGroupSheet(
        initialSexFocus: prefillFromFilters && _sexFilter != 'any'
            ? _sexFilter
            : 'all',
        initialFormat: prefillFromFilters && _formatFilter != 'all'
            ? _formatFilter
            : 'online',
        initialBookFocus: prefillFromFilters && _bookFilter != 'all'
            ? _bookFilter
            : 'big-book',
        initialFellowship: prefillFromFilters ? _fellowshipFilter : 'any',
        initialAttributes:
            prefillFromFilters ? _attrFilters.toList() : const [],
        initialAreaLabel: prefillFromFilters && _originLabel != 'Your approximate area'
            ? _originLabel
            : (prof?.areaLabel ?? ''),
        initialLat: prefillFromFilters ? _originLat : null,
        initialLng: prefillFromFilters ? _originLng : null,
        creatorDisplayName: prof?.displayName,
        creatorWillingToMentor: prof?.willingToMentor,
      ),
      initialSize: 0.92,
    );
    if (created != null && mounted) {
      await _refreshAll();
      if (mounted) {
        await _openGroupDetail(created.id, initial: created);
      }
    }
  }

  Future<void> _openGroupDetail(String groupId, {StudyGroup? initial}) async {
    await showAppSheet<bool>(
      context,
      StudyGroupDetailSheet(
        groupId: groupId,
        initialGroup: initial,
        defaultDisplayName: _me?.profile?.displayName,
        originLat: _originLat,
        originLng: _originLng,
        onAskCopilot: widget.onAskCopilot == null
            ? null
            : (prompt) {
                Navigator.of(context).pop();
                widget.onAskCopilot!(prompt);
              },
        onHidden: () => _hideGroup(groupId),
      ),
      initialSize: 0.92,
    );
    if (mounted) {
      await _refreshAll();
    }
  }

  Future<void> _hideGroup(String groupId) async {
    setState(() => _hiddenGroupIds.add(groupId));
    await ref
        .read(sharedPreferencesProvider)
        .setStringList(_kHiddenGroupsKey, _hiddenGroupIds.toList());
  }

  Future<void> _hideProfile(String memberId) async {
    setState(() => _hiddenProfileIds.add(memberId));
    await ref
        .read(sharedPreferencesProvider)
        .setStringList(_kHiddenProfilesKey, _hiddenProfileIds.toList());
  }

  Future<void> _requestToStudy(StudyProfile target) async {
    final noteCtrl = TextEditingController();
    final nameCtrl = TextEditingController(
      text: _me?.profile?.displayName ?? '',
    );
    var selectedBook =
        target.books.isNotEmpty ? target.books.first : 'big-book';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Study with ${target.displayName}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  target.willingToMentor
                      ? '${target.displayName} is willing to study the 12 steps with someone newer as a peer study mentor (not a sponsor).'
                      : 'Send a peer book-study invite. If accepted, a small study group opens right here in the app.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: AppSpacing.md),
                if (_me?.profile == null) ...[
                  TextField(
                    controller: nameCtrl,
                    maxLength: 40,
                    decoration: const InputDecoration(
                      labelText: 'Your first name or handle',
                      hintText: 'e.g., Sam R.',
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                DropdownButtonFormField<String>(
                  initialValue: selectedBook,
                  decoration: const InputDecoration(
                    labelText: 'Literature to study',
                  ),
                  items: [
                    for (final b in kStudyBooks)
                      DropdownMenuItem(value: b.id, child: Text(b.label)),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => selectedBook = v);
                  },
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: noteCtrl,
                  maxLines: 3,
                  maxLength: 400,
                  decoration: const InputDecoration(
                    labelText: 'Short intro note (optional)',
                    hintText:
                        'e.g., I am newer and would love to read Steps 1–3 together.',
                  ),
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
              child: const Text('Send request'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      try {
        await ref.read(studyRepositoryProvider).createRequest(
              toMemberId: target.memberId,
              bookFocus: selectedBook,
              note: noteCtrl.text.trim(),
              fromDisplayName:
                  _me?.profile == null ? nameCtrl.text.trim() : null,
            );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Study request sent to ${target.displayName}.'),
            ),
          );
          await _loadMe();
        }
      } catch (e) {
        if (mounted) {
          setState(
            () => _error = e.toString().replaceFirst('Exception: ', ''),
          );
        }
      }
    }
    noteCtrl.dispose();
    nameCtrl.dispose();
  }

  Future<void> _respondToRequest(StudyRequest req, String action) async {
    try {
      final result = await ref
          .read(studyRepositoryProvider)
          .respondRequest(req.id, action: action);
      if (!mounted) return;
      await _refreshAll();
      if (action == 'accept' && result.group != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Study group created! Opening your shared study space.'),
          ),
        );
        await _openGroupDetail(result.group!.id, initial: result.group);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> _saveProfile() async {
    final name = _profNameCtrl.text.trim();
    if (name.length < 2) {
      setState(
        () => _error =
            'Please choose a first name or anonymous handle (at least 2 characters).',
      );
      return;
    }
    setState(() {
      _savingProfile = true;
      _error = null;
    });
    try {
      final areaText = _profAreaCtrl.text.trim();
      final areaChanged = areaText != _profSavedAreaLabel;
      final saved = await ref.read(studyRepositoryProvider).upsertProfile(
            displayName: name,
            willingToMentor: _profWillingMentor,
            seekingPartner: _profSeekingPartner,
            isListed: _profIsListed,
            sex: _profSex,
            fellowship: _profFellowship,
            studyFormat: _profFormat,
            books: _profBooks.toList(),
            stepFocus: _profStepFocus,
            attributes: _profAttrs.toList(),
            availability: _profAvailCtrl.text.trim(),
            bio: _profBioCtrl.text.trim(),
            areaLabel: _profClearArea || areaChanged ? '' : _profSavedAreaLabel,
            locationQuery:
                !_profClearArea && areaChanged && areaText.isNotEmpty
                    ? areaText
                    : null,
            clearArea: _profClearArea || (areaChanged && areaText.isEmpty),
          );
      if (!mounted) return;
      setState(() {
        _savingProfile = false;
        _hydrateProfileForm(saved);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved.willingToMentor
                ? 'Study profile saved — listed as a 12-Step Study Mentor.'
                : 'Study profile saved.',
          ),
        ),
      );
      await _refreshAll();
    } catch (e) {
      if (mounted) {
        setState(() {
          _savingProfile = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _deleteProfile() async {
    final ok = await confirmDialog(
      context,
      title: 'Delete study profile?',
      message:
          'This removes your profile from the Study Mentors & Partners directory and cancels pending study requests.',
      confirmLabel: 'Delete profile',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await ref.read(studyRepositoryProvider).deleteProfile();
      if (!mounted) return;
      setState(() {
        _profileHydrated = false;
        _profNameCtrl.clear();
        _profAvailCtrl.clear();
        _profBioCtrl.clear();
        _profAreaCtrl.clear();
        _profSavedAreaLabel = '';
        _profWillingMentor = false;
        _profAttrs.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Study profile deleted.')),
      );
      await _refreshAll();
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> _reportProfile(StudyProfile target) async {
    final ctrl = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Report ${target.displayName}'),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          maxLength: 500,
          decoration: const InputDecoration(
            labelText: 'Describe the concern',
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
    await ref.read(studyRepositoryProvider).reportConcern(
          targetType: 'profile',
          targetId: target.memberId,
          reason: reason,
        );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Concern reported. Thank you.')),
      );
    }
  }

  // ── Filter bar shared by Groups & Mentors tabs ─────────────────────────────

  Widget _buildDiscoveryToolbar({required bool forGroups}) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final activeCount = _activeFilterCount;
    final allFilterAttrs = <String>{
      ...kCuratedStudyAttributes.map((a) => a.id),
      ..._attrFilters,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _areaSearchCtrl,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _applyAreaSearch(),
                decoration: InputDecoration(
                  hintText: 'City or region (optional)',
                  prefixIcon: const Icon(Icons.location_on_outlined, size: 20),
                  suffixIcon: _originLat != null
                      ? IconButton(
                          tooltip: 'Clear area',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: _clearAreaFilter,
                        )
                      : null,
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            IconButton(
              tooltip: 'Use approximate area',
              onPressed: _locating ? null : _useApproximateDeviceArea,
              icon: _locating
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.my_location_outlined),
            ),
            Badge(
              isLabelVisible: activeCount > 0,
              label: Text('$activeCount'),
              child: IconButton.filledTonal(
                tooltip: 'Filters',
                onPressed: () =>
                    setState(() => _filtersExpanded = !_filtersExpanded),
                icon: Icon(
                  _filtersExpanded ? Icons.tune : Icons.filter_list_outlined,
                ),
              ),
            ),
          ],
        ),
        if (_originLabel.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Near $_originLabel:',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              for (final r in kStudyRadiusOptionsMi)
                AppChip(
                  label: '$r mi',
                  active: _radiusMi == r,
                  onTap: () {
                    setState(() => _radiusMi = r);
                    unawaited(_loadGroups());
                    unawaited(_loadProfiles());
                  },
                ),
              AppChip(
                label: 'Any distance',
                active: _radiusMi == null,
                onTap: () {
                  setState(() => _radiusMi = null);
                  unawaited(_loadGroups());
                  unawaited(_loadProfiles());
                },
              ),
            ],
          ),
        ],
        if (_filtersExpanded) ...[
          const SizedBox(height: AppSpacing.md),
          Card(
            margin: EdgeInsets.zero,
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
                          'Filter study partners & groups',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (activeCount > 0)
                        TextButton(
                          onPressed: _clearAllFilters,
                          child: const Text('Reset'),
                        ),
                    ],
                  ),
                  Text(
                    kStudyLocationPrivacyNotice,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextField(
                    controller: _keywordCtrl,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) {
                      unawaited(_loadGroups());
                      unawaited(_loadProfiles());
                    },
                    decoration: InputDecoration(
                      labelText: 'Keyword (book, topic, schedule…)',
                      isDense: true,
                      suffixIcon: IconButton(
                        tooltip: 'Apply keyword filter',
                        icon: const Icon(Icons.search),
                        onPressed: () {
                          unawaited(_loadGroups());
                          unawaited(_loadProfiles());
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    forGroups ? 'Group focus (sex / gender)' : 'Sex / gender',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Wrap(
                    spacing: AppSpacing.xs,
                    runSpacing: AppSpacing.xs,
                    children: [
                      AppChip(
                        label: 'Any',
                        active: _sexFilter == 'any',
                        onTap: () {
                          setState(() => _sexFilter = 'any');
                          unawaited(_loadGroups());
                          unawaited(_loadProfiles());
                        },
                      ),
                      if (forGroups)
                        AppChip(
                          label: 'Open to all',
                          active: _sexFilter == 'all',
                          onTap: () {
                            setState(() => _sexFilter = 'all');
                            unawaited(_loadGroups());
                          },
                        ),
                      for (final opt in const [
                        StudyOption('women', 'Women'),
                        StudyOption('men', 'Men'),
                        StudyOption('non_binary', 'Non-binary'),
                      ])
                        AppChip(
                          label: opt.label,
                          active: _sexFilter == opt.id,
                          onTap: () {
                            setState(() => _sexFilter = opt.id);
                            unawaited(_loadGroups());
                            unawaited(_loadProfiles());
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    'Format',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Wrap(
                    spacing: AppSpacing.xs,
                    runSpacing: AppSpacing.xs,
                    children: [
                      for (final opt in const [
                        StudyOption('all', 'All formats'),
                        StudyOption('online', 'Online'),
                        StudyOption('in_person', 'In-person'),
                        StudyOption('hybrid', 'Hybrid'),
                      ])
                        AppChip(
                          label: opt.label,
                          active: _formatFilter == opt.id,
                          onTap: () {
                            setState(() => _formatFilter = opt.id);
                            unawaited(_loadGroups());
                            unawaited(_loadProfiles());
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    'Literature',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Wrap(
                    spacing: AppSpacing.xs,
                    runSpacing: AppSpacing.xs,
                    children: [
                      AppChip(
                        label: 'Any book',
                        active: _bookFilter == 'all',
                        onTap: () {
                          setState(() => _bookFilter = 'all');
                          unawaited(_loadGroups());
                          unawaited(_loadProfiles());
                        },
                      ),
                      for (final b in kStudyBooks.take(6))
                        AppChip(
                          label: b.id == 'big-book'
                              ? 'Big Book'
                              : b.id == '12-and-12'
                                  ? '12 & 12'
                                  : b.label,
                          active: _bookFilter == b.id,
                          onTap: () {
                            setState(() => _bookFilter = b.id);
                            unawaited(_loadGroups());
                            unawaited(_loadProfiles());
                          },
                        ),
                    ],
                  ),
                  if (forGroups) ...[
                    const SizedBox(height: AppSpacing.md),
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.xs,
                      children: [
                        AppChip(
                          label: 'Has a study mentor',
                          icon: Icons.volunteer_activism_outlined,
                          active: _hasMentorFilter,
                          onTap: () {
                            setState(() => _hasMentorFilter = !_hasMentorFilter);
                            unawaited(_loadGroups());
                          },
                        ),
                        AppChip(
                          label: 'Open spots only',
                          active: _openOnlyFilter,
                          onTap: () {
                            setState(() => _openOnlyFilter = !_openOnlyFilter);
                            unawaited(_loadGroups());
                          },
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    'Self-described attributes',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Wrap(
                    spacing: AppSpacing.xs,
                    runSpacing: AppSpacing.xs,
                    children: [
                      for (final slug in allFilterAttrs)
                        AppChip(
                          label: formatAttributeSlug(slug),
                          active: _attrFilters.contains(slug),
                          onTap: () {
                            setState(() {
                              if (_attrFilters.contains(slug)) {
                                _attrFilters.remove(slug);
                              } else {
                                _attrFilters.add(slug);
                              }
                            });
                            unawaited(_loadGroups());
                            unawaited(_loadProfiles());
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _customFilterAttrCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Filter by custom attribute',
                            hintText: 'e.g., night-shift, healthcare',
                            isDense: true,
                          ),
                          onSubmitted: (_) => _addCustomFilterAttr(),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      FilledButton.tonal(
                        onPressed: _addCustomFilterAttr,
                        child: const Text('Add'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  // ── Tab 0: Self-Forming Study Groups ───────────────────────────────────────

  List<Widget> _buildGroupsTab(ThemeData theme, ColorScheme cs) {
    final visible =
        _groups.where((g) => !_hiddenGroupIds.contains(g.id)).toList();

    return [
      const NoticeCard(
        icon: Icons.menu_book_outlined,
        tone: AppTone.info,
        child: Text(kStudyPurposeNotice),
      ),
      const SizedBox(height: AppSpacing.md),
      _buildDiscoveryToolbar(forGroups: true),
      const SizedBox(height: AppSpacing.md),
      Row(
        children: [
          Expanded(
            child: Text(
              _loadingGroups
                  ? 'Finding study groups…'
                  : '${visible.length} ${visible.length == 1 ? 'study group' : 'study groups'}',
              style: theme.textTheme.titleSmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          FilledButton.icon(
            onPressed: () => _openCreateGroup(prefillFromFilters: true),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Start a group'),
          ),
        ],
      ),
      const SizedBox(height: AppSpacing.md),
      if (_loadingGroups && visible.isEmpty)
        const Padding(
          padding: EdgeInsets.all(AppSpacing.xl),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (visible.isEmpty)
        Card(
          color: cs.surfaceContainerLow,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No study groups match these filters yet.',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Study groups here are self-forming — start one with your '
                  'current filters so others looking for the same book, area, '
                  'or shared attributes can join you.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: [
                    FilledButton.icon(
                      onPressed: () =>
                          _openCreateGroup(prefillFromFilters: true),
                      icon: const Icon(Icons.group_add_outlined),
                      label: const Text('Start a group with these filters'),
                    ),
                    if (_activeFilterCount > 0)
                      OutlinedButton(
                        onPressed: _clearAllFilters,
                        child: const Text('Clear filters'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        )
      else
        for (final g in visible) _buildGroupCard(g, theme, cs),
    ];
  }

  Widget _buildGroupCard(StudyGroup g, ThemeData theme, ColorScheme cs) {
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSpacing.radius),
        onTap: () => _openGroupDetail(g.id, initial: g),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          g.title,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${studyLabelFor(kStudyBooks, g.bookFocus)}'
                          '${g.currentReading.isNotEmpty ? ' · ${g.currentReading}' : ''}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.primary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (g.isMember)
                    const StatusTag('Joined', tone: AppTone.success)
                  else
                    StatusTag(
                      '${g.memberCount}/${g.maxMembers}',
                      icon: Icons.people_outline,
                      tone: AppTone.info,
                    ),
                ],
              ),
              if (g.description.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  g.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  if (g.hasMentor)
                    const StatusTag(
                      'Study mentor in group',
                      icon: Icons.volunteer_activism_outlined,
                      tone: AppTone.success,
                    ),
                  StatusTag(
                    studyLabelFor(kStudyGroupSexFocusOptions, g.sexFocus),
                  ),
                  StatusTag(
                    studyLabelFor(kStudyGroupFormatOptions, g.studyFormat),
                  ),
                  if (g.areaLabel.isNotEmpty)
                    StatusTag(
                      g.distanceBand != null
                          ? '${g.areaLabel} · ${g.distanceBand}'
                          : g.areaLabel,
                      icon: Icons.location_on_outlined,
                    ),
                  if (g.cadence.isNotEmpty)
                    StatusTag(g.cadence, icon: Icons.schedule_outlined),
                ],
              ),
              if (g.attributes.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xs),
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: [
                    for (final attr in g.attributes.take(6))
                      StatusTag(formatAttributeSlug(attr)),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ── Tab 1: Study Mentors & Study Partners ──────────────────────────────────

  List<Widget> _buildMentorsTab(ThemeData theme, ColorScheme cs) {
    final visible = _profiles
        .where((p) => !_hiddenProfileIds.contains(p.memberId))
        .toList();

    return [
      NoticeCard(
        icon: Icons.volunteer_activism_outlined,
        tone: AppTone.info,
        action: TextButton(
          onPressed: () => setState(() => _tab = 2),
          child: const Text('Offer to mentor'),
        ),
        child: const Text(
          'Study Mentors are members willing to walk through the 12 steps and '
          'literature with someone newer — peer book study, not sponsorship.',
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(
            value: true,
            label: Text('Study Mentors'),
            icon: Icon(Icons.volunteer_activism_outlined, size: 18),
          ),
          ButtonSegment(
            value: false,
            label: Text('All Study Partners'),
            icon: Icon(Icons.people_outline, size: 18),
          ),
        ],
        selected: {_mentorsOnlyFilter},
        onSelectionChanged: (s) {
          setState(() => _mentorsOnlyFilter = s.first);
          unawaited(_loadProfiles());
        },
      ),
      const SizedBox(height: AppSpacing.md),
      _buildDiscoveryToolbar(forGroups: false),
      const SizedBox(height: AppSpacing.md),
      if (_loadingProfiles && visible.isEmpty)
        const Padding(
          padding: EdgeInsets.all(AppSpacing.xl),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (visible.isEmpty)
        Card(
          color: cs.surfaceContainerLow,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _mentorsOnlyFilter
                      ? 'No study mentors match these filters yet.'
                      : 'No study partners match these filters yet.',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Try widening your filters, switching to All Study Partners, '
                  'or adding your own profile in My Study so others can find you.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: [
                    FilledButton.tonal(
                      onPressed: () => setState(() => _tab = 2),
                      child: const Text('Set up my study profile'),
                    ),
                    if (_activeFilterCount > 0)
                      OutlinedButton(
                        onPressed: _clearAllFilters,
                        child: const Text('Clear filters'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        )
      else
        for (final p in visible) _buildProfileCard(p, theme, cs),
    ];
  }

  Widget _buildProfileCard(StudyProfile p, ThemeData theme, ColorScheme cs) {
    final outgoingPending = _me?.outgoingRequests.any(
          (r) => r.toMemberId == p.memberId && r.status == 'pending',
        ) ??
        false;

    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    p.displayName,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (p.willingToMentor)
                  const StatusTag(
                    'Study Mentor',
                    icon: Icons.volunteer_activism_outlined,
                    tone: AppTone.success,
                  ),
                PopupMenuButton<String>(
                  tooltip: 'More options',
                  onSelected: (v) {
                    if (v == 'report') _reportProfile(p);
                    if (v == 'hide') _hideProfile(p.memberId);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'report', child: Text('Report concern')),
                    PopupMenuItem(value: 'hide', child: Text('Hide profile')),
                  ],
                ),
              ],
            ),
            if (p.willingToMentor)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Text(
                  'Willing to study the 12 steps with someone newer (peer book study)',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.success,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: [
                if (p.areaLabel.isNotEmpty)
                  StatusTag(
                    p.distanceBand != null
                        ? '${p.areaLabel} · ${p.distanceBand}'
                        : p.areaLabel,
                    icon: Icons.location_on_outlined,
                  ),
                if (p.sex != 'unspecified')
                  StatusTag(studyLabelFor(kStudyProfileSexOptions, p.sex)),
                StatusTag(
                  studyLabelFor(kStudyProfileFormatOptions, p.studyFormat),
                ),
                if (p.fellowship != 'any')
                  StatusTag(studyLabelFor(kStudyFellowships, p.fellowship)),
                if (p.stepFocus != 'any')
                  StatusTag(
                    studyLabelFor(kStudyStepFocusOptions, p.stepFocus),
                    tone: AppTone.info,
                  ),
              ],
            ),
            if (p.books.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Literature: ${p.books.map((b) => studyLabelFor(kStudyBooks, b)).join(', ')}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
            if (p.bio.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(p.bio, style: theme.textTheme.bodyMedium),
            ],
            if (p.availability.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Availability: ${p.availability}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
            if (p.attributes.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  for (final attr in p.attributes)
                    StatusTag(formatAttributeSlug(attr)),
                ],
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                onPressed: outgoingPending ? null : () => _requestToStudy(p),
                icon: Icon(
                  outgoingPending
                      ? Icons.hourglass_top_outlined
                      : Icons.menu_book_outlined,
                  size: 18,
                ),
                label: Text(
                  outgoingPending ? 'Request pending' : 'Request to study',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Tab 2: My Study Profile, Requests & Groups ─────────────────────────────

  List<Widget> _buildMyStudyTab(ThemeData theme, ColorScheme cs) {
    final incoming = (_me?.incomingRequests ?? const [])
        .where((r) => r.status == 'pending')
        .toList();
    final outgoing = _me?.outgoingRequests ?? const [];
    final myGroups = _me?.groups ?? const [];
    final allProfileAttrs = <String>{
      ...kCuratedStudyAttributes.map((a) => a.id),
      ..._profAttrs,
    };

    return [
      if (_loadingMe && _me == null)
        const Padding(
          padding: EdgeInsets.all(AppSpacing.xl),
          child: Center(child: CircularProgressIndicator()),
        ),
      if (incoming.isNotEmpty) ...[
        const SectionHeader('Incoming study requests'),
        for (final req in incoming)
          Card(
            margin: const EdgeInsets.only(bottom: AppSpacing.sm),
            color: cs.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${req.fromDisplayName} wants to study ${studyLabelFor(kStudyBooks, req.bookFocus)}',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (req.note.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(req.note, style: theme.textTheme.bodyMedium),
                  ],
                  const SizedBox(height: AppSpacing.sm),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    children: [
                      FilledButton.icon(
                        onPressed: () => _respondToRequest(req, 'accept'),
                        icon: const Icon(Icons.check, size: 18),
                        label: const Text('Accept & start study group'),
                      ),
                      OutlinedButton(
                        onPressed: () => _respondToRequest(req, 'decline'),
                        child: const Text('Decline'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
      if (myGroups.isNotEmpty) ...[
        const SectionHeader('My study groups'),
        for (final g in myGroups) _buildGroupCard(g, theme, cs),
      ],
      if (outgoing.isNotEmpty) ...[
        const SectionHeader('Sent study requests'),
        for (final req in outgoing)
          Card(
            margin: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: ListTile(
              title: Text(req.toDisplayName),
              subtitle: Text(
                '${studyLabelFor(kStudyBooks, req.bookFocus)} · ${req.status}',
              ),
              trailing: req.status == 'pending'
                  ? TextButton(
                      onPressed: () => _respondToRequest(req, 'cancel'),
                      child: const Text('Cancel'),
                    )
                  : (req.status == 'accepted' && req.formedGroupId != null)
                      ? FilledButton.tonal(
                          onPressed: () =>
                              _openGroupDetail(req.formedGroupId!),
                          child: const Text('Open group'),
                        )
                      : null,
            ),
          ),
      ],
      const SectionHeader('My Study Profile (opt-in)'),
      const NoticeCard(
        icon: Icons.shield_outlined,
        tone: AppTone.info,
        child: Text(
          'Only save what you want others to see. Use a first name or handle, '
          'and remember: this is for peer 12-step book study, not sponsorship.',
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      Card(
        margin: EdgeInsets.zero,
        color: _profWillingMentor
            ? cs.successContainer.withValues(alpha: 0.45)
            : cs.surfaceContainerLow,
        child: SwitchListTile(
          key: const ValueKey('mentor-willing-switch'),
          title: const Text(
            'Willing to study the 12 steps with someone newer',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: const Text(
            'Marks you as a Study Mentor so newer members can find you to read '
            'and discuss the literature together (not a sponsor role).',
          ),
          value: _profWillingMentor,
          onChanged: (v) => setState(() => _profWillingMentor = v),
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Looking for study partners or a group'),
        value: _profSeekingPartner,
        onChanged: (v) => setState(() => _profSeekingPartner = v),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Visible in the Study Mentors & Partners directory'),
        subtitle: const Text(
          'Turn off anytime to pause your listing without deleting your profile.',
        ),
        value: _profIsListed,
        onChanged: (v) => setState(() => _profIsListed = v),
      ),
      const SizedBox(height: AppSpacing.md),
      TextField(
        controller: _profNameCtrl,
        maxLength: 40,
        decoration: const InputDecoration(
          labelText: 'First name or anonymous handle',
          hintText: 'e.g., Alex M. or QuietReader',
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      DropdownButtonFormField<String>(
        initialValue: _profSex,
        decoration: const InputDecoration(labelText: 'Sex / gender (optional)'),
        items: [
          for (final s in kStudyProfileSexOptions)
            DropdownMenuItem(value: s.id, child: Text(s.label)),
        ],
        onChanged: (v) {
          if (v != null) setState(() => _profSex = v);
        },
      ),
      const SizedBox(height: AppSpacing.md),
      DropdownButtonFormField<String>(
        initialValue: _profFellowship,
        decoration: const InputDecoration(labelText: 'Fellowship (optional)'),
        items: [
          for (final f in kStudyFellowships)
            DropdownMenuItem(value: f.id, child: Text(f.label)),
        ],
        onChanged: (v) {
          if (v != null) setState(() => _profFellowship = v);
        },
      ),
      const SizedBox(height: AppSpacing.md),
      DropdownButtonFormField<String>(
        initialValue: _profFormat,
        decoration: const InputDecoration(labelText: 'Preferred study format'),
        items: [
          for (final f in kStudyProfileFormatOptions)
            DropdownMenuItem(value: f.id, child: Text(f.label)),
        ],
        onChanged: (v) {
          if (v != null) setState(() => _profFormat = v);
        },
      ),
      const SizedBox(height: AppSpacing.md),
      DropdownButtonFormField<String>(
        initialValue: _profStepFocus,
        decoration: const InputDecoration(labelText: 'Step study focus'),
        items: [
          for (final s in kStudyStepFocusOptions)
            DropdownMenuItem(value: s.id, child: Text(s.label)),
        ],
        onChanged: (v) {
          if (v != null) setState(() => _profStepFocus = v);
        },
      ),
      const SectionHeader('Books you want to study'),
      Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          for (final b in kStudyBooks)
            AppChip(
              label: b.id == 'big-book'
                  ? 'Big Book'
                  : b.id == '12-and-12'
                      ? '12 & 12'
                      : b.label,
              active: _profBooks.contains(b.id),
              onTap: () {
                setState(() {
                  if (_profBooks.contains(b.id) && _profBooks.length > 1) {
                    _profBooks.remove(b.id);
                  } else {
                    _profBooks.add(b.id);
                  }
                });
              },
            ),
        ],
      ),
      const SectionHeader('Approximate area (optional)'),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _profAreaCtrl,
              decoration: const InputDecoration(
                labelText: 'City or region',
                hintText: 'e.g., Portland, OR (optional)',
                helperText: kStudyLocationPrivacyNotice,
                helperMaxLines: 3,
              ),
              onChanged: (_) => _profClearArea = false,
            ),
          ),
          if (_profAreaCtrl.text.isNotEmpty)
            IconButton(
              tooltip: 'Clear area',
              icon: const Icon(Icons.close),
              onPressed: () {
                setState(() {
                  _profAreaCtrl.clear();
                  _profClearArea = true;
                });
              },
            ),
        ],
      ),
      const SectionHeader('Self-described attributes'),
      Text(
        'Pick or add attributes that help you find study partners you relate to.',
        style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
      ),
      const SizedBox(height: AppSpacing.sm),
      Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          for (final slug in allProfileAttrs)
            AppChip(
              label: formatAttributeSlug(slug),
              active: _profAttrs.contains(slug),
              onTap: () {
                setState(() {
                  if (_profAttrs.contains(slug)) {
                    _profAttrs.remove(slug);
                  } else if (_profAttrs.length < 10) {
                    _profAttrs.add(slug);
                  }
                });
              },
            ),
        ],
      ),
      const SizedBox(height: AppSpacing.sm),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _profCustomAttrCtrl,
              decoration: const InputDecoration(
                labelText: 'Add a custom self-described attribute',
                hintText: 'e.g., night-shift, healthcare, artists',
              ),
              onSubmitted: (_) => _addCustomProfileAttr(),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          FilledButton.tonal(
            onPressed: _addCustomProfileAttr,
            child: const Text('Add'),
          ),
        ],
      ),
      const SizedBox(height: AppSpacing.md),
      TextField(
        controller: _profAvailCtrl,
        maxLength: 120,
        decoration: const InputDecoration(
          labelText: 'Availability (optional)',
          hintText: 'e.g., Weeknights after 7pm, Saturday mornings',
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      TextField(
        controller: _profBioCtrl,
        maxLines: 3,
        maxLength: 500,
        decoration: const InputDecoration(
          labelText: 'About your study style (optional)',
          hintText:
              'e.g., Enjoy reading the Big Book slowly and sharing practical experience.',
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      Row(
        children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: _savingProfile ? null : _saveProfile,
              icon: _savingProfile
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: Text(_savingProfile ? 'Saving…' : 'Save study profile'),
            ),
          ),
          if (_me?.profile != null) ...[
            const SizedBox(width: AppSpacing.sm),
            OutlinedButton(
              onPressed: _savingProfile ? null : _deleteProfile,
              child: const Text('Delete'),
            ),
          ],
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final pendingIncomingCount = (_me?.incomingRequests ?? const [])
        .where((r) => r.status == 'pending')
        .length;

    return AppSheet(
      header: SheetHeader(
        icon: AppIcons.stepStudy,
        title: 'Step Study',
        subtitle: 'Peer 12-step book study · not sponsorship',
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _refreshAll,
          ),
        ],
        bottom: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.sm,
          ),
          child: SegmentedButton<int>(
            segments: [
              const ButtonSegment(
                value: 0,
                label: Text('Groups'),
              ),
              const ButtonSegment(
                value: 1,
                label: Text('Mentors'),
              ),
              ButtonSegment(
                value: 2,
                label: Text(
                  pendingIncomingCount > 0
                      ? 'My Study ($pendingIncomingCount)'
                      : 'My Study',
                ),
              ),
            ],
            selected: {_tab},
            onSelectionChanged: (s) => setState(() => _tab = s.first),
          ),
        ),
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
        if (_tab == 0) ..._buildGroupsTab(theme, cs),
        if (_tab == 1) ..._buildMentorsTab(theme, cs),
        if (_tab == 2) ..._buildMyStudyTab(theme, cs),
      ],
    );
  }
}
