import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sobriety_copilot_mobile/data/models/study_models.dart';
import 'package:sobriety_copilot_mobile/data/repositories/study_repository.dart';
import 'package:sobriety_copilot_mobile/features/study/step_study_sheet.dart';
import 'package:sobriety_copilot_mobile/providers.dart';
import 'package:sobriety_copilot_mobile/theme/tokens.dart';

class FakeStudyRepository implements StudyRepository {
  StudyProfile? myProfile;
  final List<StudyProfile> directory;
  final List<StudyGroup> groups;
  final List<StudyRequest> incomingRequests;
  final List<StudyRequest> outgoingRequests;

  String? lastSexFilter;
  bool lastHasMentorFilter = false;
  List<String>? lastAttrFilters;
  bool lastMentorsOnly = false;
  bool? lastSavedWillingToMentor;
  List<String>? lastSavedAttributes;
  String? lastCreatedGroupTitle;
  String? lastPostedPassageRef;
  String? lastPostedBody;

  FakeStudyRepository({
    this.myProfile,
    List<StudyProfile>? directory,
    List<StudyGroup>? groups,
    List<StudyRequest>? incomingRequests,
    List<StudyRequest>? outgoingRequests,
  })  : directory = directory ?? [],
        groups = groups ?? [],
        incomingRequests = incomingRequests ?? [],
        outgoingRequests = outgoingRequests ?? [];

  @override
  Future<StudyMePayload> getMe() async {
    return StudyMePayload(
      memberId: 'me_test_001',
      profile: myProfile,
      groups: groups.where((g) => g.isMember).toList(),
      incomingRequests: incomingRequests,
      outgoingRequests: outgoingRequests,
    );
  }

  @override
  Future<StudyProfile> upsertProfile({
    required String displayName,
    required bool willingToMentor,
    bool seekingPartner = true,
    bool isListed = true,
    String sex = 'unspecified',
    String fellowship = 'any',
    String studyFormat = 'either',
    List<String> books = const ['big-book'],
    String stepFocus = 'any',
    List<String> attributes = const [],
    String availability = '',
    String bio = '',
    String areaLabel = '',
    String? locationQuery,
    double? lat,
    double? lng,
    bool clearArea = false,
  }) async {
    lastSavedWillingToMentor = willingToMentor;
    lastSavedAttributes = List<String>.from(attributes);
    myProfile = StudyProfile(
      memberId: 'me_test_001',
      displayName: displayName,
      willingToMentor: willingToMentor,
      seekingPartner: seekingPartner,
      isListed: isListed,
      sex: sex,
      fellowship: fellowship,
      studyFormat: studyFormat,
      books: books,
      stepFocus: stepFocus,
      attributes: attributes,
      availability: availability,
      bio: bio,
      areaLabel: clearArea
          ? ''
          : (locationQuery != null && locationQuery.isNotEmpty
              ? '$locationQuery area'
              : areaLabel),
      hasArea: !clearArea &&
          ((locationQuery != null && locationQuery.isNotEmpty) ||
              areaLabel.isNotEmpty),
    );
    return myProfile!;
  }

  @override
  Future<void> deleteProfile() async {
    myProfile = null;
  }

  @override
  Future<List<StudyProfile>> listProfiles({
    bool mentorsOnly = false,
    String? sex,
    String? fellowship,
    String? studyFormat,
    String? book,
    String? stepFocus,
    List<String>? attributes,
    String? q,
    double? lat,
    double? lng,
    double? radiusMi,
  }) async {
    lastMentorsOnly = mentorsOnly;
    lastSexFilter = sex;
    lastAttrFilters = attributes;
    return directory.where((p) {
      if (mentorsOnly && !p.willingToMentor) return false;
      if (sex != null && p.sex != sex) return false;
      if (attributes != null &&
          attributes.isNotEmpty &&
          !attributes.every(p.attributes.contains)) {
        return false;
      }
      return true;
    }).toList();
  }

  @override
  Future<List<StudyGroup>> listGroups({
    String? sexFocus,
    String? fellowship,
    String? studyFormat,
    String? bookFocus,
    List<String>? attributes,
    bool hasMentor = false,
    bool openOnly = true,
    String? q,
    double? lat,
    double? lng,
    double? radiusMi,
  }) async {
    lastSexFilter = sexFocus;
    lastHasMentorFilter = hasMentor;
    lastAttrFilters = attributes;
    return groups.where((g) {
      if (sexFocus != null && g.sexFocus != sexFocus) return false;
      if (hasMentor && !g.hasMentor) return false;
      if (attributes != null &&
          attributes.isNotEmpty &&
          !attributes.every(g.attributes.contains)) {
        return false;
      }
      return true;
    }).toList();
  }

  @override
  Future<StudyGroup> createGroup({
    required String title,
    String description = '',
    String bookFocus = 'big-book',
    String currentReading = '',
    String sexFocus = 'all',
    String fellowship = 'any',
    String studyFormat = 'online',
    String cadence = '',
    String meetingLink = '',
    List<String> attributes = const [],
    int maxMembers = 6,
    String areaLabel = '',
    String? locationQuery,
    double? lat,
    double? lng,
    String? creatorDisplayName,
    bool? creatorWillingToMentor,
  }) async {
    lastCreatedGroupTitle = title;
    final grp = StudyGroup(
      id: 'grp_new_${groups.length + 1}',
      title: title,
      description: description,
      bookFocus: bookFocus,
      currentReading: currentReading,
      sexFocus: sexFocus,
      fellowship: fellowship,
      studyFormat: studyFormat,
      cadence: cadence,
      attributes: attributes,
      maxMembers: maxMembers,
      memberCount: 1,
      spotsLeft: maxMembers - 1,
      mentorCount: (creatorWillingToMentor ?? false) ? 1 : 0,
      hasMentor: creatorWillingToMentor ?? false,
      isOpen: true,
      areaLabel: locationQuery != null && locationQuery.isNotEmpty
          ? '$locationQuery area'
          : areaLabel,
      isMember: true,
      isOrganizer: true,
      meetingLink: meetingLink,
      members: [
        StudyGroupMember(
          memberId: 'me_test_001',
          displayName: creatorDisplayName ?? myProfile?.displayName ?? 'Alex M.',
          role: 'organizer',
          willingToMentor: creatorWillingToMentor ?? false,
        ),
      ],
    );
    groups.insert(0, grp);
    return grp;
  }

  @override
  Future<StudyGroup> getGroup(
    String groupId, {
    double? lat,
    double? lng,
  }) async {
    return groups.firstWhere((g) => g.id == groupId);
  }

  @override
  Future<StudyGroup> updateGroup(
    String groupId, {
    String? title,
    String? description,
    String? bookFocus,
    String? currentReading,
    String? sexFocus,
    String? fellowship,
    String? studyFormat,
    String? cadence,
    String? meetingLink,
    List<String>? attributes,
    int? maxMembers,
    bool? isOpen,
  }) async {
    return getGroup(groupId);
  }

  @override
  Future<StudyGroup> joinGroup(String groupId, {String? displayName}) async {
    final idx = groups.indexWhere((g) => g.id == groupId);
    final old = groups[idx];
    final updated = StudyGroup(
      id: old.id,
      title: old.title,
      description: old.description,
      bookFocus: old.bookFocus,
      currentReading: old.currentReading,
      sexFocus: old.sexFocus,
      fellowship: old.fellowship,
      studyFormat: old.studyFormat,
      cadence: old.cadence,
      attributes: old.attributes,
      maxMembers: old.maxMembers,
      memberCount: old.memberCount + 1,
      spotsLeft: old.spotsLeft - 1,
      mentorCount: old.mentorCount,
      hasMentor: old.hasMentor,
      isOpen: old.isOpen,
      areaLabel: old.areaLabel,
      distanceBand: old.distanceBand,
      isMember: true,
      members: [
        ...old.members,
        StudyGroupMember(
          memberId: 'me_test_001',
          displayName: displayName ?? 'Study member',
          role: 'member',
          willingToMentor: false,
        ),
      ],
      messages: old.messages,
    );
    groups[idx] = updated;
    return updated;
  }

  @override
  Future<void> leaveGroup(String groupId) async {}

  @override
  Future<StudyGroupMessage> postMessage(
    String groupId, {
    required String body,
    String passageRef = '',
  }) async {
    lastPostedBody = body;
    lastPostedPassageRef = passageRef;
    final msg = StudyGroupMessage(
      id: 'msg_1',
      groupId: groupId,
      memberId: 'me_test_001',
      authorName: myProfile?.displayName ?? 'Alex M.',
      passageRef: passageRef,
      body: body,
    );
    final idx = groups.indexWhere((g) => g.id == groupId);
    final old = groups[idx];
    groups[idx] = StudyGroup(
      id: old.id,
      title: old.title,
      description: old.description,
      bookFocus: old.bookFocus,
      currentReading: old.currentReading,
      sexFocus: old.sexFocus,
      fellowship: old.fellowship,
      studyFormat: old.studyFormat,
      cadence: old.cadence,
      attributes: old.attributes,
      maxMembers: old.maxMembers,
      memberCount: old.memberCount,
      spotsLeft: old.spotsLeft,
      mentorCount: old.mentorCount,
      hasMentor: old.hasMentor,
      isOpen: old.isOpen,
      areaLabel: old.areaLabel,
      distanceBand: old.distanceBand,
      isMember: old.isMember,
      isOrganizer: old.isOrganizer,
      members: old.members,
      messages: [...old.messages, msg],
    );
    return msg;
  }

  @override
  Future<StudyRequest> createRequest({
    required String toMemberId,
    String bookFocus = 'big-book',
    String note = '',
    String? fromDisplayName,
  }) async {
    final req = StudyRequest(
      id: 'req_1',
      fromMemberId: 'me_test_001',
      fromDisplayName: fromDisplayName ?? myProfile?.displayName ?? 'Riley',
      toMemberId: toMemberId,
      toDisplayName: 'Maya',
      bookFocus: bookFocus,
      note: note,
      status: 'pending',
    );
    outgoingRequests.add(req);
    return req;
  }

  @override
  Future<StudyRequestRespondResult> respondRequest(
    String requestId, {
    required String action,
  }) async {
    final idx = incomingRequests.indexWhere((r) => r.id == requestId);
    final req = incomingRequests[idx];
    final formed = action == 'accept'
        ? StudyGroup(
            id: 'grp_formed_1',
            title: '${req.toDisplayName} & ${req.fromDisplayName} · Step Study',
            bookFocus: req.bookFocus,
            memberCount: 2,
            maxMembers: 2,
            hasMentor: true,
            mentorCount: 1,
            isMember: true,
            isOrganizer: true,
          )
        : null;
    if (formed != null) groups.insert(0, formed);
    final updated = StudyRequest(
      id: req.id,
      fromMemberId: req.fromMemberId,
      fromDisplayName: req.fromDisplayName,
      toMemberId: req.toMemberId,
      toDisplayName: req.toDisplayName,
      bookFocus: req.bookFocus,
      note: req.note,
      status: action == 'accept' ? 'accepted' : 'declined',
      formedGroupId: formed?.id,
    );
    incomingRequests[idx] = updated;
    return StudyRequestRespondResult(request: updated, group: formed);
  }

  @override
  Future<void> reportConcern({
    required String targetType,
    required String targetId,
    required String reason,
  }) async {}
}

Future<void> _pumpStudySheet(
  WidgetTester tester,
  FakeStudyRepository repo, {
  int initialTab = 0,
  Size viewport = const Size(800, 900),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues(const {});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        studyRepositoryProvider.overrideWithValue(repo),
      ],
      child: MaterialApp(
        theme: buildLightTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: StepStudySheet(initialTab: initialTab),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _scrollAndTap(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(
    target,
    250,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  test('StudyProfile and StudyGroup models parse coarse location only', () {
    final p = StudyProfile.fromJson({
      'member_id': 'm1',
      'display_name': 'Maya',
      'willing_to_mentor': true,
      'sex': 'women',
      'attributes': ['newcomer-friendly', 'night-shift'],
      'area_label': 'Portland area, Oregon',
      'distance_band': 'Within 50 mi',
    });
    expect(p.willingToMentor, isTrue);
    expect(p.areaLabel, 'Portland area, Oregon');
    expect(p.distanceBand, 'Within 50 mi');
    expect(formatAttributeSlug('night-shift'), 'Night Shift');
  });

  testWidgets(
    'shows non-sponsorship book-study framing and filters groups by sex, mentor, and attributes',
    (tester) async {
      final repo = FakeStudyRepository(
        groups: [
          const StudyGroup(
            id: 'g1',
            title: 'Sunday Morning Big Book Readers',
            description: 'Reading 5 pages together each week.',
            bookFocus: 'big-book',
            currentReading: 'Chapter 5 — How It Works',
            sexFocus: 'women',
            studyFormat: 'hybrid',
            attributes: ['newcomer-friendly', 'morning-reader'],
            memberCount: 2,
            maxMembers: 6,
            spotsLeft: 4,
            hasMentor: true,
            mentorCount: 1,
            areaLabel: 'Portland area, Oregon',
            distanceBand: 'Same area (< 25 mi)',
          ),
          const StudyGroup(
            id: 'g2',
            title: 'Late Night 12 & 12 Study',
            bookFocus: '12-and-12',
            sexFocus: 'men',
            studyFormat: 'online',
            attributes: ['evening-reader'],
            memberCount: 3,
            maxMembers: 8,
            spotsLeft: 5,
            hasMentor: false,
            mentorCount: 0,
          ),
        ],
      );

      await _pumpStudySheet(tester, repo, initialTab: 0);

      // Non-sponsorship framing is clear and visible
      expect(find.textContaining('not sponsorship'), findsWidgets);
      expect(find.text('Sunday Morning Big Book Readers'), findsOneWidget);
      expect(find.text('Portland area, Oregon · Same area (< 25 mi)'),
          findsOneWidget);
      expect(find.text('Study mentor in group'), findsOneWidget);

      // Expand filters and select Women + Has a study mentor
      await tester.tap(find.byTooltip('Filters'));
      await tester.pumpAndSettle();
      await _scrollAndTap(tester, find.text('Women'));
      await _scrollAndTap(tester, find.text('Has a study mentor'));

      expect(repo.lastSexFilter, 'women');
      expect(repo.lastHasMentorFilter, isTrue);
      await tester.scrollUntilVisible(
        find.text('Sunday Morning Big Book Readers'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Sunday Morning Big Book Readers'), findsOneWidget);
      expect(find.text('Late Night 12 & 12 Study'), findsNothing);
    },
  );

  testWidgets(
    'My Study tab lets a user opt in as a 12-Step Study Mentor with custom self-described attributes',
    (tester) async {
      final repo = FakeStudyRepository();
      await _pumpStudySheet(tester, repo, initialTab: 2);

      // Toggle mentor willingness switch
      final mentorSwitch = find.byKey(const ValueKey('mentor-willing-switch'));
      await _scrollAndTap(tester, mentorSwitch);

      // Enter anonymous handle
      final handleField =
          find.widgetWithText(TextField, 'First name or anonymous handle');
      await tester.scrollUntilVisible(
        handleField,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(handleField, 'Jordan R.');

      // Add a custom self-described attribute
      final customField = find.widgetWithText(
        TextField,
        'Add a custom self-described attribute',
      );
      await tester.scrollUntilVisible(
        customField,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(customField, 'night-shift');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(find.text('Night Shift'), findsOneWidget);

      // Save profile
      final saveBtn = find.widgetWithText(FilledButton, 'Save study profile');
      await _scrollAndTap(tester, saveBtn);

      expect(repo.lastSavedWillingToMentor, isTrue);
      expect(repo.lastSavedAttributes, contains('night-shift'));
      expect(repo.myProfile?.displayName, 'Jordan R.');
    },
  );

  testWidgets(
    'Mentors tab filters Study Mentors and sends a study request',
    (tester) async {
      final repo = FakeStudyRepository(
        myProfile: const StudyProfile(
          memberId: 'me_test_001',
          displayName: 'Riley',
          willingToMentor: false,
        ),
        directory: [
          const StudyProfile(
            memberId: 'mentor_1',
            displayName: 'Maya',
            willingToMentor: true,
            sex: 'women',
            books: ['big-book'],
            attributes: ['newcomer-friendly'],
            areaLabel: 'Portland area, Oregon',
            distanceBand: 'Within 50 mi',
            bio: 'Happy to walk through Steps 1-3 together.',
          ),
          const StudyProfile(
            memberId: 'partner_2',
            displayName: 'Sam',
            willingToMentor: false,
            sex: 'men',
            books: ['12-and-12'],
          ),
        ],
      );

      await _pumpStudySheet(tester, repo, initialTab: 1);

      // Defaults to Study Mentors only
      expect(repo.lastMentorsOnly, isTrue);
      expect(find.text('Maya'), findsOneWidget);
      expect(find.text('Sam'), findsNothing);

      // Send a study request to Maya
      await _scrollAndTap(tester, find.text('Request to study'));
      expect(find.text('Study with Maya'), findsOneWidget);
      await tester.tap(find.text('Send request'));
      await tester.pumpAndSettle();

      expect(repo.outgoingRequests, hasLength(1));
      expect(repo.outgoingRequests.first.toMemberId, 'mentor_1');
      expect(find.text('Request pending'), findsOneWidget);
    },
  );

  testWidgets(
    'accepting an incoming study request auto-forms and opens a study group',
    (tester) async {
      final repo = FakeStudyRepository(
        myProfile: const StudyProfile(
          memberId: 'me_test_001',
          displayName: 'Maya',
          willingToMentor: true,
        ),
        incomingRequests: [
          const StudyRequest(
            id: 'req_in_1',
            fromMemberId: 'newer_1',
            fromDisplayName: 'Riley',
            toMemberId: 'me_test_001',
            toDisplayName: 'Maya',
            bookFocus: 'big-book',
            note: 'Would love to study Steps 1-3 together!',
            status: 'pending',
          ),
        ],
      );

      await _pumpStudySheet(tester, repo, initialTab: 2);
      expect(find.text('My Study (1)'), findsOneWidget);
      expect(find.textContaining('Riley wants to study'), findsOneWidget);

      await _scrollAndTap(tester, find.text('Accept & start study group'));
      expect(find.text('Maya & Riley · Step Study'), findsWidgets);
    },
  );

  testWidgets(
    'joining a study group unlocks book-study notes and lets members post a reflection',
    (tester) async {
      final repo = FakeStudyRepository(
        myProfile: const StudyProfile(
          memberId: 'me_test_001',
          displayName: 'Alex M.',
          willingToMentor: false,
        ),
        groups: [
          const StudyGroup(
            id: 'g_join',
            title: 'Evening 12 & 12 Book Study',
            bookFocus: '12-and-12',
            currentReading: 'Step 1',
            memberCount: 1,
            maxMembers: 6,
            spotsLeft: 5,
            isOpen: true,
            isMember: false,
            members: [
              StudyGroupMember(
                memberId: 'org_1',
                displayName: 'Chris',
                role: 'organizer',
                willingToMentor: true,
              ),
            ],
          ),
        ],
      );

      await _pumpStudySheet(tester, repo, initialTab: 0);
      await _scrollAndTap(tester, find.text('Evening 12 & 12 Book Study'));

      // Join group
      await _scrollAndTap(tester, find.text('Join study group'));

      // Post a literature reflection
      final refField = find.widgetWithText(
        TextField,
        'Passage / page reference (optional)',
      );
      await tester.scrollUntilVisible(
        refField,
        250,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.enterText(refField, '12 & 12 p. 21');
      final bodyField = find.widgetWithText(
        TextField,
        'Share a study reflection or note',
      );
      await tester.scrollUntilVisible(
        bodyField,
        250,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.enterText(bodyField, 'Powerlessness opened the door for me.');
      final postBtn = find.widgetWithText(FilledButton, 'Post note');
      await tester.scrollUntilVisible(
        postBtn,
        250,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(postBtn);
      await tester.pumpAndSettle();

      expect(repo.lastPostedPassageRef, '12 & 12 p. 21');
      expect(repo.lastPostedBody, 'Powerlessness opened the door for me.');
      expect(find.text('12 & 12 p. 21'), findsOneWidget);
    },
  );

  testWidgets(
    'Step Study sheet renders cleanly on narrow mobile screen at 200% text scale',
    (tester) async {
      final repo = FakeStudyRepository();
      for (final tab in [0, 1, 2]) {
        await _pumpStudySheet(
          tester,
          repo,
          initialTab: tab,
          viewport: const Size(390, 844),
          textScale: 2.0,
        );
        expect(tester.takeException(), isNull, reason: 'tab $tab');
      }
    },
  );
}
