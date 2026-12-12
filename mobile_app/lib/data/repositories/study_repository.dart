import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sobriety_copilot_mobile/data/models/study_models.dart';

/// Anonymous per-install credentials for Step Study (`memberId` + high-entropy
/// `token`, never tied to email, phone, or real name).
class StudyIdentity {
  final String memberId;
  final String token;

  const StudyIdentity({required this.memberId, required this.token});

  static const String _kTokenPrefsKey = 'sc_study_session_token_v1';

  static String _randomHex(int bytes) {
    final rng = Random.secure();
    final sb = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      sb.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  /// Loads or lazily generates a secret token bound to [memberId].
  static StudyIdentity loadOrCreate(
    SharedPreferences prefs, {
    required String memberId,
  }) {
    var token = prefs.getString(_kTokenPrefsKey);
    if (token == null || token.length < 32) {
      token = _randomHex(24);
      prefs.setString(_kTokenPrefsKey, token);
    }
    return StudyIdentity(memberId: memberId, token: token);
  }
}

/// Abstract repository so UI tests can inject an in-memory fake cleanly.
abstract class StudyRepository {
  Future<StudyMePayload> getMe();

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
  });

  Future<void> deleteProfile();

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
  });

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
  });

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
  });

  Future<StudyGroup> getGroup(String groupId, {double? lat, double? lng});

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
  });

  Future<StudyGroup> joinGroup(String groupId, {String? displayName});

  Future<void> leaveGroup(String groupId);

  Future<StudyGroupMessage> postMessage(
    String groupId, {
    required String body,
    String passageRef = '',
  });

  Future<StudyRequest> createRequest({
    required String toMemberId,
    String bookFocus = 'big-book',
    String note = '',
    String? fromDisplayName,
  });

  Future<StudyRequestRespondResult> respondRequest(
    String requestId, {
    required String action,
  });

  Future<void> reportConcern({
    required String targetType,
    required String targetId,
    required String reason,
  });
}

class HttpStudyRepository implements StudyRepository {
  final http.Client client;
  final String Function() baseUrl;
  final StudyIdentity Function() identity;

  HttpStudyRepository({
    required this.client,
    required this.baseUrl,
    required this.identity,
  });

  String get _base => baseUrl().replaceAll(RegExp(r'/+$'), '');

  Map<String, String> _headers({bool jsonBody = false}) {
    final id = identity();
    return {
      'X-Study-Member-Id': id.memberId,
      'X-Study-Token': id.token,
      if (jsonBody) 'Content-Type': 'application/json',
    };
  }

  String _errorFor(http.Response res) {
    try {
      final decoded = json.decode(res.body);
      if (decoded is Map) {
        if (decoded['error'] != null) return decoded['error'].toString();
        if (decoded['detail'] != null) return decoded['detail'].toString();
      }
    } catch (_) {}
    final reason = res.reasonPhrase;
    if (reason != null && reason.isNotEmpty) {
      return 'HTTP ${res.statusCode}: $reason';
    }
    return 'HTTP ${res.statusCode}';
  }

  Map<String, dynamic> _decodeMap(http.Response res) {
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception(_errorFor(res));
    }
    final decoded = json.decode(res.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected response from server.');
    }
    return decoded;
  }

  @override
  Future<StudyMePayload> getMe() async {
    final uri = Uri.parse('$_base/api/study/me');
    final res = await client.get(uri, headers: _headers());
    return StudyMePayload.fromJson(_decodeMap(res));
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
    final uri = Uri.parse('$_base/api/study/profile');
    final res = await client.put(
      uri,
      headers: _headers(jsonBody: true),
      body: json.encode({
        'display_name': displayName,
        'willing_to_mentor': willingToMentor,
        'seeking_partner': seekingPartner,
        'is_listed': isListed,
        'sex': sex,
        'fellowship': fellowship,
        'study_format': studyFormat,
        'books': books,
        'step_focus': stepFocus,
        'attributes': attributes,
        'availability': availability,
        'bio': bio,
        'area_label': areaLabel,
        if (locationQuery != null && locationQuery.trim().isNotEmpty)
          'location_query': locationQuery.trim(),
        if (lat != null) 'lat': lat,
        if (lng != null) 'lng': lng,
        'clear_area': clearArea,
      }),
    );
    final data = _decodeMap(res);
    return StudyProfile.fromJson(data['profile'] as Map<String, dynamic>);
  }

  @override
  Future<void> deleteProfile() async {
    final uri = Uri.parse('$_base/api/study/profile');
    final res = await client.delete(uri, headers: _headers());
    _decodeMap(res);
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
    final params = <String, String>{};
    if (mentorsOnly) params['mentors_only'] = 'true';
    if (sex != null && sex.isNotEmpty && sex != 'all' && sex != 'any') {
      params['sex'] = sex;
    }
    if (fellowship != null && fellowship.isNotEmpty && fellowship != 'any') {
      params['fellowship'] = fellowship;
    }
    if (studyFormat != null &&
        studyFormat.isNotEmpty &&
        studyFormat != 'all' &&
        studyFormat != 'either') {
      params['study_format'] = studyFormat;
    }
    if (book != null && book.isNotEmpty && book != 'all' && book != 'any') {
      params['book'] = book;
    }
    if (stepFocus != null &&
        stepFocus.isNotEmpty &&
        stepFocus != 'all' &&
        stepFocus != 'any') {
      params['step_focus'] = stepFocus;
    }
    if (attributes != null && attributes.isNotEmpty) {
      params['attributes'] = attributes.join(',');
    }
    if (q != null && q.trim().isNotEmpty) params['q'] = q.trim();
    if (lat != null && lng != null) {
      params['lat'] = lat.toString();
      params['lng'] = lng.toString();
      if (radiusMi != null) params['radius_mi'] = radiusMi.toString();
    }

    final uri =
        Uri.parse('$_base/api/study/profiles').replace(queryParameters: params);
    final res = await client.get(uri, headers: _headers());
    final data = _decodeMap(res);
    final list = data['profiles'];
    if (list is! List) return const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(StudyProfile.fromJson)
        .toList();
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
    final params = <String, String>{
      'open_only': openOnly ? 'true' : 'false',
    };
    if (hasMentor) params['has_mentor'] = 'true';
    if (sexFocus != null && sexFocus.isNotEmpty && sexFocus != 'any') {
      params['sex_focus'] = sexFocus;
    }
    if (fellowship != null && fellowship.isNotEmpty && fellowship != 'any') {
      params['fellowship'] = fellowship;
    }
    if (studyFormat != null &&
        studyFormat.isNotEmpty &&
        studyFormat != 'all' &&
        studyFormat != 'any') {
      params['study_format'] = studyFormat;
    }
    if (bookFocus != null &&
        bookFocus.isNotEmpty &&
        bookFocus != 'all' &&
        bookFocus != 'any') {
      params['book_focus'] = bookFocus;
    }
    if (attributes != null && attributes.isNotEmpty) {
      params['attributes'] = attributes.join(',');
    }
    if (q != null && q.trim().isNotEmpty) params['q'] = q.trim();
    if (lat != null && lng != null) {
      params['lat'] = lat.toString();
      params['lng'] = lng.toString();
      if (radiusMi != null) params['radius_mi'] = radiusMi.toString();
    }

    final uri =
        Uri.parse('$_base/api/study/groups').replace(queryParameters: params);
    final res = await client.get(uri, headers: _headers());
    final data = _decodeMap(res);
    final list = data['groups'];
    if (list is! List) return const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(StudyGroup.fromJson)
        .toList();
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
    final uri = Uri.parse('$_base/api/study/groups');
    final res = await client.post(
      uri,
      headers: _headers(jsonBody: true),
      body: json.encode({
        'title': title,
        'description': description,
        'book_focus': bookFocus,
        'current_reading': currentReading,
        'sex_focus': sexFocus,
        'fellowship': fellowship,
        'study_format': studyFormat,
        'cadence': cadence,
        'meeting_link': meetingLink,
        'attributes': attributes,
        'max_members': maxMembers,
        'area_label': areaLabel,
        if (locationQuery != null && locationQuery.trim().isNotEmpty)
          'location_query': locationQuery.trim(),
        if (lat != null) 'lat': lat,
        if (lng != null) 'lng': lng,
        if (creatorDisplayName != null)
          'creator_display_name': creatorDisplayName,
        if (creatorWillingToMentor != null)
          'creator_willing_to_mentor': creatorWillingToMentor,
      }),
    );
    final data = _decodeMap(res);
    return StudyGroup.fromJson(data['group'] as Map<String, dynamic>);
  }

  @override
  Future<StudyGroup> getGroup(
    String groupId, {
    double? lat,
    double? lng,
  }) async {
    final params = <String, String>{};
    if (lat != null && lng != null) {
      params['lat'] = lat.toString();
      params['lng'] = lng.toString();
    }
    final uri = Uri.parse('$_base/api/study/groups/$groupId')
        .replace(queryParameters: params.isEmpty ? null : params);
    final res = await client.get(uri, headers: _headers());
    final data = _decodeMap(res);
    return StudyGroup.fromJson(data['group'] as Map<String, dynamic>);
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
    final uri = Uri.parse('$_base/api/study/groups/$groupId');
    final body = <String, dynamic>{};
    if (title != null) body['title'] = title;
    if (description != null) body['description'] = description;
    if (bookFocus != null) body['book_focus'] = bookFocus;
    if (currentReading != null) body['current_reading'] = currentReading;
    if (sexFocus != null) body['sex_focus'] = sexFocus;
    if (fellowship != null) body['fellowship'] = fellowship;
    if (studyFormat != null) body['study_format'] = studyFormat;
    if (cadence != null) body['cadence'] = cadence;
    if (meetingLink != null) body['meeting_link'] = meetingLink;
    if (attributes != null) body['attributes'] = attributes;
    if (maxMembers != null) body['max_members'] = maxMembers;
    if (isOpen != null) body['is_open'] = isOpen;

    final res = await client.patch(
      uri,
      headers: _headers(jsonBody: true),
      body: json.encode(body),
    );
    final data = _decodeMap(res);
    return StudyGroup.fromJson(data['group'] as Map<String, dynamic>);
  }

  @override
  Future<StudyGroup> joinGroup(String groupId, {String? displayName}) async {
    final uri = Uri.parse('$_base/api/study/groups/$groupId/join');
    final res = await client.post(
      uri,
      headers: _headers(jsonBody: true),
      body: json.encode({
        if (displayName != null && displayName.trim().isNotEmpty)
          'display_name': displayName.trim(),
      }),
    );
    final data = _decodeMap(res);
    return StudyGroup.fromJson(data['group'] as Map<String, dynamic>);
  }

  @override
  Future<void> leaveGroup(String groupId) async {
    final uri = Uri.parse('$_base/api/study/groups/$groupId/leave');
    final res = await client.post(uri, headers: _headers());
    _decodeMap(res);
  }

  @override
  Future<StudyGroupMessage> postMessage(
    String groupId, {
    required String body,
    String passageRef = '',
  }) async {
    final uri = Uri.parse('$_base/api/study/groups/$groupId/messages');
    final res = await client.post(
      uri,
      headers: _headers(jsonBody: true),
      body: json.encode({
        'body': body,
        'passage_ref': passageRef,
      }),
    );
    final data = _decodeMap(res);
    return StudyGroupMessage.fromJson(data['message'] as Map<String, dynamic>);
  }

  @override
  Future<StudyRequest> createRequest({
    required String toMemberId,
    String bookFocus = 'big-book',
    String note = '',
    String? fromDisplayName,
  }) async {
    final uri = Uri.parse('$_base/api/study/requests');
    final res = await client.post(
      uri,
      headers: _headers(jsonBody: true),
      body: json.encode({
        'to_member_id': toMemberId,
        'book_focus': bookFocus,
        'note': note,
        if (fromDisplayName != null && fromDisplayName.trim().isNotEmpty)
          'from_display_name': fromDisplayName.trim(),
      }),
    );
    final data = _decodeMap(res);
    return StudyRequest.fromJson(data['request'] as Map<String, dynamic>);
  }

  @override
  Future<StudyRequestRespondResult> respondRequest(
    String requestId, {
    required String action,
  }) async {
    final uri = Uri.parse('$_base/api/study/requests/$requestId/respond');
    final res = await client.post(
      uri,
      headers: _headers(jsonBody: true),
      body: json.encode({'action': action}),
    );
    final data = _decodeMap(res);
    final req = StudyRequest.fromJson(data['request'] as Map<String, dynamic>);
    final rawGroup = data['group'];
    return StudyRequestRespondResult(
      request: req,
      group: rawGroup is Map<String, dynamic>
          ? StudyGroup.fromJson(rawGroup)
          : null,
    );
  }

  @override
  Future<void> reportConcern({
    required String targetType,
    required String targetId,
    required String reason,
  }) async {
    final uri = Uri.parse('$_base/api/study/reports');
    final res = await client.post(
      uri,
      headers: _headers(jsonBody: true),
      body: json.encode({
        'target_type': targetType,
        'target_id': targetId,
        'reason': reason,
      }),
    );
    _decodeMap(res);
  }
}
