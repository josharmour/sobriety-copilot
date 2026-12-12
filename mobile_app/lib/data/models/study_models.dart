/// Data models and curated options for 12-Step Book Study Mentors &
/// Self-Forming Study Groups.
///
/// Privacy note: models intentionally have NO exact coordinate or exact
/// distance fields — only coarse `areaLabel` and broad `distanceBand`.
library;

class StudyOption {
  final String id;
  final String label;
  const StudyOption(this.id, this.label);
}

const String kStudyPurposeNotice =
    'Peer 12-step book study — not sponsorship. This space is for reading the '
    'literature together, studying the 12 steps, and sharing experience with '
    'study partners and study mentors. For a sponsor, connect with members at '
    'your fellowship meetings.';

const String kStudyLocationPrivacyNotice =
    'Your exact location is never saved or shown. Areas are snapped to a '
    'rough ~15–20 mile regional grid and shared only as broad distance ranges.';

const List<StudyOption> kStudyBooks = [
  StudyOption('big-book', 'Alcoholics Anonymous (Big Book)'),
  StudyOption('12-and-12', 'Twelve Steps & Twelve Traditions'),
  StudyOption('living-sober', 'Living Sober'),
  StudyOption('as-bill-sees-it', 'As Bill Sees It'),
  StudyOption('daily-reflections', 'Daily Reflections'),
  StudyOption('na-basic-text', 'NA Basic Text'),
  StudyOption('step-working-guide', 'Step Working Guide'),
  StudyOption('other', 'Other recovery literature'),
];

const List<StudyOption> kStudyStepFocusOptions = [
  StudyOption('any', 'Any / All 12 Steps'),
  StudyOption('steps-1-3', 'Steps 1–3'),
  StudyOption('steps-4-5', 'Steps 4–5'),
  StudyOption('steps-6-9', 'Steps 6–9'),
  StudyOption('steps-10-12', 'Steps 10–12'),
  StudyOption('book-study', 'Chapter-by-chapter book study'),
  StudyOption('traditions', 'Twelve Traditions'),
];

const List<StudyOption> kStudyProfileSexOptions = [
  StudyOption('unspecified', 'Prefer not to say'),
  StudyOption('women', 'Women'),
  StudyOption('men', 'Men'),
  StudyOption('non_binary', 'Non-binary'),
];

const List<StudyOption> kStudyGroupSexFocusOptions = [
  StudyOption('all', 'Open to all'),
  StudyOption('women', "Women's study"),
  StudyOption('men', "Men's study"),
  StudyOption('non_binary', 'Non-binary / Gender-inclusive'),
];

const List<StudyOption> kStudyProfileFormatOptions = [
  StudyOption('either', 'Online or in-person'),
  StudyOption('online', 'Online only'),
  StudyOption('in_person', 'In-person'),
];

const List<StudyOption> kStudyGroupFormatOptions = [
  StudyOption('online', 'Online'),
  StudyOption('in_person', 'In-person'),
  StudyOption('hybrid', 'Hybrid'),
];

const List<StudyOption> kStudyFellowships = [
  StudyOption('any', 'Any 12-Step'),
  StudyOption('aa', 'A.A.'),
  StudyOption('na', 'N.A.'),
  StudyOption('al_anon', 'Al-Anon'),
  StudyOption('ca', 'C.A.'),
  StudyOption('cma', 'C.M.A.'),
  StudyOption('other', 'Other fellowship'),
];

const List<StudyOption> kCuratedStudyAttributes = [
  StudyOption('newcomer-friendly', 'Newcomer-friendly'),
  StudyOption('line-by-line', 'Line-by-line reading'),
  StudyOption('young-people', 'Young people'),
  StudyOption('lgbtq+', 'LGBTQ+'),
  StudyOption('secular-agnostic', 'Secular / Agnostic'),
  StudyOption('parents', 'Parents'),
  StudyOption('veterans', 'Veterans'),
  StudyOption('professionals', 'Professionals'),
  StudyOption('morning-reader', 'Morning reader'),
  StudyOption('evening-reader', 'Evening reader'),
  StudyOption('weekend-study', 'Weekend study'),
  StudyOption('quiet-paced', 'Quiet & unhurried'),
  StudyOption('long-term-recovery', 'Long-term recovery'),
  StudyOption('returning-to-steps', 'Returning to the steps'),
  StudyOption('spanish-speaking', 'Spanish-speaking'),
];

const List<int> kStudyRadiusOptionsMi = [25, 50, 100, 250];

String studyLabelFor(List<StudyOption> options, String id) {
  for (final opt in options) {
    if (opt.id == id) return opt.label;
  }
  return formatAttributeSlug(id);
}

String formatAttributeSlug(String slug) {
  for (final opt in kCuratedStudyAttributes) {
    if (opt.id == slug) return opt.label;
  }
  final words = slug
      .split('-')
      .where((w) => w.isNotEmpty)
      .map((w) => w[0].toUpperCase() + w.substring(1))
      .toList();
  return words.isEmpty ? slug : words.join(' ');
}

List<String> _stringList(dynamic raw) {
  if (raw is List) {
    return raw.map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
  }
  return const [];
}

double _asDouble(dynamic raw) {
  if (raw is num) return raw.toDouble();
  return double.tryParse(raw?.toString() ?? '') ?? 0;
}

int _asInt(dynamic raw, [int fallback = 0]) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw?.toString() ?? '') ?? fallback;
}

class StudyProfile {
  final String memberId;
  final String displayName;
  final bool willingToMentor;
  final bool seekingPartner;
  final bool isListed;
  final String sex;
  final String fellowship;
  final String studyFormat;
  final List<String> books;
  final String stepFocus;
  final List<String> attributes;
  final String availability;
  final String bio;
  final String areaLabel;
  final bool hasArea;
  final String? distanceBand;
  final double updatedAt;

  const StudyProfile({
    required this.memberId,
    required this.displayName,
    required this.willingToMentor,
    this.seekingPartner = true,
    this.isListed = true,
    this.sex = 'unspecified',
    this.fellowship = 'any',
    this.studyFormat = 'either',
    this.books = const ['big-book'],
    this.stepFocus = 'any',
    this.attributes = const [],
    this.availability = '',
    this.bio = '',
    this.areaLabel = '',
    this.hasArea = false,
    this.distanceBand,
    this.updatedAt = 0,
  });

  factory StudyProfile.fromJson(Map<String, dynamic> json) {
    return StudyProfile(
      memberId: json['member_id']?.toString() ?? '',
      displayName: json['display_name']?.toString() ?? 'Study member',
      willingToMentor: json['willing_to_mentor'] == true,
      seekingPartner: json['seeking_partner'] != false,
      isListed: json['is_listed'] != false,
      sex: json['sex']?.toString() ?? 'unspecified',
      fellowship: json['fellowship']?.toString() ?? 'any',
      studyFormat: json['study_format']?.toString() ?? 'either',
      books: _stringList(json['books']),
      stepFocus: json['step_focus']?.toString() ?? 'any',
      attributes: _stringList(json['attributes']),
      availability: json['availability']?.toString() ?? '',
      bio: json['bio']?.toString() ?? '',
      areaLabel: json['area_label']?.toString() ?? '',
      hasArea: json['has_area'] == true,
      distanceBand: json['distance_band']?.toString(),
      updatedAt: _asDouble(json['updated_at']),
    );
  }
}

class StudyGroupMember {
  final String memberId;
  final String displayName;
  final String role;
  final bool willingToMentor;
  final List<String> attributes;
  final String areaLabel;
  final double joinedAt;

  const StudyGroupMember({
    required this.memberId,
    required this.displayName,
    required this.role,
    required this.willingToMentor,
    this.attributes = const [],
    this.areaLabel = '',
    this.joinedAt = 0,
  });

  factory StudyGroupMember.fromJson(Map<String, dynamic> json) {
    return StudyGroupMember(
      memberId: json['member_id']?.toString() ?? '',
      displayName: json['display_name']?.toString() ?? 'Study member',
      role: json['role']?.toString() ?? 'member',
      willingToMentor: json['willing_to_mentor'] == true,
      attributes: _stringList(json['attributes']),
      areaLabel: json['area_label']?.toString() ?? '',
      joinedAt: _asDouble(json['joined_at']),
    );
  }
}

class StudyGroupMessage {
  final String id;
  final String groupId;
  final String memberId;
  final String authorName;
  final String passageRef;
  final String body;
  final double createdAt;

  const StudyGroupMessage({
    required this.id,
    required this.groupId,
    required this.memberId,
    required this.authorName,
    this.passageRef = '',
    required this.body,
    this.createdAt = 0,
  });

  factory StudyGroupMessage.fromJson(Map<String, dynamic> json) {
    return StudyGroupMessage(
      id: json['id']?.toString() ?? '',
      groupId: json['group_id']?.toString() ?? '',
      memberId: json['member_id']?.toString() ?? '',
      authorName: json['author_name']?.toString() ?? 'Study member',
      passageRef: json['passage_ref']?.toString() ?? '',
      body: json['body']?.toString() ?? '',
      createdAt: _asDouble(json['created_at']),
    );
  }
}

class StudyGroup {
  final String id;
  final String title;
  final String description;
  final String bookFocus;
  final String currentReading;
  final String sexFocus;
  final String fellowship;
  final String studyFormat;
  final String cadence;
  final List<String> attributes;
  final int maxMembers;
  final int memberCount;
  final int spotsLeft;
  final int mentorCount;
  final bool hasMentor;
  final bool isOpen;
  final bool acceptingMembers;
  final String areaLabel;
  final bool hasArea;
  final String? distanceBand;
  final bool isMember;
  final bool isOrganizer;
  final String meetingLink;
  final List<StudyGroupMember> members;
  final List<StudyGroupMessage> messages;
  final double createdAt;
  final double updatedAt;

  const StudyGroup({
    required this.id,
    required this.title,
    this.description = '',
    this.bookFocus = 'big-book',
    this.currentReading = '',
    this.sexFocus = 'all',
    this.fellowship = 'any',
    this.studyFormat = 'online',
    this.cadence = '',
    this.attributes = const [],
    this.maxMembers = 6,
    this.memberCount = 1,
    this.spotsLeft = 5,
    this.mentorCount = 0,
    this.hasMentor = false,
    this.isOpen = true,
    this.acceptingMembers = true,
    this.areaLabel = '',
    this.hasArea = false,
    this.distanceBand,
    this.isMember = false,
    this.isOrganizer = false,
    this.meetingLink = '',
    this.members = const [],
    this.messages = const [],
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  factory StudyGroup.fromJson(Map<String, dynamic> json) {
    final rawMembers = json['members'];
    final rawMessages = json['messages'];
    return StudyGroup(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      bookFocus: json['book_focus']?.toString() ?? 'big-book',
      currentReading: json['current_reading']?.toString() ?? '',
      sexFocus: json['sex_focus']?.toString() ?? 'all',
      fellowship: json['fellowship']?.toString() ?? 'any',
      studyFormat: json['study_format']?.toString() ?? 'online',
      cadence: json['cadence']?.toString() ?? '',
      attributes: _stringList(json['attributes']),
      maxMembers: _asInt(json['max_members'], 6),
      memberCount: _asInt(json['member_count'], 1),
      spotsLeft: _asInt(json['spots_left'], 0),
      mentorCount: _asInt(json['mentor_count'], 0),
      hasMentor: json['has_mentor'] == true,
      isOpen: json['is_open'] == true,
      acceptingMembers: json['accepting_members'] != false,
      areaLabel: json['area_label']?.toString() ?? '',
      hasArea: json['has_area'] == true,
      distanceBand: json['distance_band']?.toString(),
      isMember: json['is_member'] == true,
      isOrganizer: json['is_organizer'] == true,
      meetingLink: json['meeting_link']?.toString() ?? '',
      members: rawMembers is List
          ? rawMembers
              .whereType<Map<String, dynamic>>()
              .map(StudyGroupMember.fromJson)
              .toList()
          : const [],
      messages: rawMessages is List
          ? rawMessages
              .whereType<Map<String, dynamic>>()
              .map(StudyGroupMessage.fromJson)
              .toList()
          : const [],
      createdAt: _asDouble(json['created_at']),
      updatedAt: _asDouble(json['updated_at']),
    );
  }
}

class StudyRequest {
  final String id;
  final String fromMemberId;
  final String fromDisplayName;
  final bool fromWillingToMentor;
  final String fromAreaLabel;
  final String toMemberId;
  final String toDisplayName;
  final bool toWillingToMentor;
  final String toAreaLabel;
  final String bookFocus;
  final String note;
  final String status;
  final String? formedGroupId;
  final double createdAt;
  final double updatedAt;

  const StudyRequest({
    required this.id,
    required this.fromMemberId,
    required this.fromDisplayName,
    this.fromWillingToMentor = false,
    this.fromAreaLabel = '',
    required this.toMemberId,
    required this.toDisplayName,
    this.toWillingToMentor = false,
    this.toAreaLabel = '',
    this.bookFocus = 'big-book',
    this.note = '',
    this.status = 'pending',
    this.formedGroupId,
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  factory StudyRequest.fromJson(Map<String, dynamic> json) {
    return StudyRequest(
      id: json['id']?.toString() ?? '',
      fromMemberId: json['from_member_id']?.toString() ?? '',
      fromDisplayName: json['from_display_name']?.toString() ?? 'Study member',
      fromWillingToMentor: json['from_willing_to_mentor'] == true,
      fromAreaLabel: json['from_area_label']?.toString() ?? '',
      toMemberId: json['to_member_id']?.toString() ?? '',
      toDisplayName: json['to_display_name']?.toString() ?? 'Study member',
      toWillingToMentor: json['to_willing_to_mentor'] == true,
      toAreaLabel: json['to_area_label']?.toString() ?? '',
      bookFocus: json['book_focus']?.toString() ?? 'big-book',
      note: json['note']?.toString() ?? '',
      status: json['status']?.toString() ?? 'pending',
      formedGroupId: json['formed_group_id']?.toString(),
      createdAt: _asDouble(json['created_at']),
      updatedAt: _asDouble(json['updated_at']),
    );
  }
}

class StudyMePayload {
  final String memberId;
  final StudyProfile? profile;
  final List<StudyGroup> groups;
  final List<StudyRequest> incomingRequests;
  final List<StudyRequest> outgoingRequests;

  const StudyMePayload({
    required this.memberId,
    this.profile,
    this.groups = const [],
    this.incomingRequests = const [],
    this.outgoingRequests = const [],
  });

  factory StudyMePayload.fromJson(Map<String, dynamic> json) {
    final rawProfile = json['profile'];
    final rawGroups = json['groups'];
    final rawIn = json['incoming_requests'];
    final rawOut = json['outgoing_requests'];
    return StudyMePayload(
      memberId: json['member_id']?.toString() ?? '',
      profile: rawProfile is Map<String, dynamic>
          ? StudyProfile.fromJson(rawProfile)
          : null,
      groups: rawGroups is List
          ? rawGroups
              .whereType<Map<String, dynamic>>()
              .map(StudyGroup.fromJson)
              .toList()
          : const [],
      incomingRequests: rawIn is List
          ? rawIn
              .whereType<Map<String, dynamic>>()
              .map(StudyRequest.fromJson)
              .toList()
          : const [],
      outgoingRequests: rawOut is List
          ? rawOut
              .whereType<Map<String, dynamic>>()
              .map(StudyRequest.fromJson)
              .toList()
          : const [],
    );
  }
}

class StudyRequestRespondResult {
  final StudyRequest request;
  final StudyGroup? group;
  const StudyRequestRespondResult({required this.request, this.group});
}
