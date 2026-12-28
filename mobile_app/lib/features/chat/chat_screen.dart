import 'dart:async';
import 'dart:convert';

import 'empty_chat_landing.dart';
import '../layout/adaptive_reading_workspace.dart';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sobriety_copilot_mobile/features/personal_memory/memory_snapshot.dart';
import 'package:sobriety_copilot_mobile/features/tts/tts_service.dart';
import 'package:sobriety_copilot_mobile/features/chat/ocr_scanner.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:sobriety_copilot_mobile/config/app_config.dart';
import 'package:sobriety_copilot_mobile/data/models/chat_models.dart';
import 'package:sobriety_copilot_mobile/data/starter_prompts.dart';
import 'package:sobriety_copilot_mobile/features/chat/chat_notifier.dart';
import 'package:sobriety_copilot_mobile/features/chat/conversations.dart';
import 'package:sobriety_copilot_mobile/features/chat/meeting_companion_sheet.dart';
import 'package:sobriety_copilot_mobile/features/chat/meeting_notes.dart';
import 'package:sobriety_copilot_mobile/features/chat/saved_passages.dart';
import 'package:sobriety_copilot_mobile/features/sheets/about_sheet.dart';
import 'package:sobriety_copilot_mobile/features/sheets/alt_recovery_sheet.dart';
import 'package:sobriety_copilot_mobile/features/sheets/crisis_sheet.dart';
import 'package:sobriety_copilot_mobile/features/sheets/meetings_sheet.dart';
import 'package:sobriety_copilot_mobile/features/study/step_study_sheet.dart';
import 'package:sobriety_copilot_mobile/features/sheets/settings_sheet.dart';
import 'package:sobriety_copilot_mobile/features/library/offline_reader.dart';
import 'package:sobriety_copilot_mobile/config/capabilities.dart';
import 'package:sobriety_copilot_mobile/features/asr/asr_manager.dart';
import 'package:sobriety_copilot_mobile/features/asr/asr_service.dart';
import 'package:sobriety_copilot_mobile/features/meditation/meditation_sheet.dart';
import 'package:sobriety_copilot_mobile/features/daily/today_sheet.dart';
import 'package:sobriety_copilot_mobile/features/daily/sms_subscription_sheet.dart';
import 'package:sobriety_copilot_mobile/features/milestones/milestone_card.dart';
import 'package:sobriety_copilot_mobile/features/graph/rag_graph_view.dart';
import 'package:sobriety_copilot_mobile/features/graph2/concept_graph_screen.dart';
import 'package:sobriety_copilot_mobile/features/chat/research_card.dart';
import 'package:sobriety_copilot_mobile/features/personal_memory/memory_distiller.dart'
    show distillerProvider, kDistillWindowTurns;
import 'package:sobriety_copilot_mobile/features/personal_memory/memory_sheet.dart';
import 'package:sobriety_copilot_mobile/features/personal_memory/personal_memory.dart';
import 'package:sobriety_copilot_mobile/providers.dart';
import 'package:sobriety_copilot_mobile/theme/tokens.dart';
import 'package:sobriety_copilot_mobile/widgets.dart';
import 'package:sobriety_copilot_mobile/features/home/day_home.dart';
import 'package:sobriety_copilot_mobile/features/daily/mood_sheet.dart';
import 'package:sobriety_copilot_mobile/features/daily/inventory_sheet.dart';

/// The app's main screen: streaming chat with sources, follow-ups, a
/// collapsible thinking panel, suggest autocomplete, the app-bar menu that
/// opens the various sheets, starter prompts when empty, and optional
/// per-message text-to-speech.
class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({
    super.key,
    this.dayHomeEnabled = const bool.fromEnvironment('DAY_HOME', defaultValue: true),
  });

  final bool dayHomeEnabled;

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

/// Menu actions surfaced by the app-bar overflow menu.
enum _MenuAction {
  today,
  meditation,
  saved,
  graph,
  meetings,
  stepStudy,
  crisis,
  altRecovery,
  settings,
  about,
}

/// Overflow-menu entries, in order. Labels match each sheet's title and the
/// icons come from [AppIcons], so an entry looks like the sheet it opens.
const List<({_MenuAction action, IconData icon, String label})> _kMenuItems = [
  (action: _MenuAction.today, icon: AppIcons.today, label: 'Today'),
  (
    action: _MenuAction.meditation,
    icon: AppIcons.meditation,
    label: 'Meditation',
  ),
  (action: _MenuAction.saved, icon: AppIcons.saved, label: 'Saved passages'),
  (action: _MenuAction.graph, icon: AppIcons.graph, label: 'Knowledge Graph'),
  (
    action: _MenuAction.meetings,
    icon: AppIcons.meetings,
    label: 'Find a meeting',
  ),
  (
    action: _MenuAction.stepStudy,
    icon: AppIcons.stepStudy,
    label: 'Step study groups',
  ),
  (
    action: _MenuAction.crisis,
    icon: AppIcons.crisis,
    label: 'Crisis resources',
  ),
  (
    action: _MenuAction.altRecovery,
    icon: AppIcons.altPaths,
    label: 'Other recovery paths',
  ),
  (action: _MenuAction.settings, icon: AppIcons.settings, label: 'Settings'),
  (action: _MenuAction.about, icon: AppIcons.about, label: 'About'),
];

/// FR11.1 'Remember this': target length for the dialog's prefilled text
/// (under [kFactTextMax] so the word-boundary cut, not a hard cap, does the
/// trimming).
const int _rememberPrefillTarget = 110;

/// FR11.1 'Remember this': normalizes a message into the dialog's prefilled
/// suggestion — collapsed whitespace, ideally <=_rememberPrefillTarget
/// chars, cut at a word boundary so no fact text ever ends mid-word.
String normalizeRememberPrefill(String raw) {
  final flat = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (flat.length <= _rememberPrefillTarget) return flat;
  var cut = flat.substring(0, _rememberPrefillTarget);
  final lastSpace = cut.lastIndexOf(' ');
  if (lastSpace > 0) cut = cut.substring(0, lastSpace);
  // A degenerate single-word blob (no space to cut at) hard-caps at 120;
  // withFactAdded would do the same anyway.
  var out = cut.trimRight();
  if (out.length > kFactTextMax) out = out.substring(0, kFactTextMax);
  return out;
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  // Conversation is the primary entry point; Today remains an optional tab.
  int _homeDestination = 1;
  Source? _readingSource;
  List<Source> _readingSources = const [];
  int _readingGeneration = 0;

  void _closeReader() => setState(() => _readingSource = null);

  Future<void> _homeAction(HomeAction action) async {
    switch (action) {
      case HomeAction.chat:
        setState(() => _homeDestination = 1);
      case HomeAction.checkIn:
        await showAppSheet(context, const MoodSheet(), initialSize: 0.9);
      case HomeAction.evening:
        await showAppSheet(context, const InventorySheet(), initialSize: 0.9);
      case HomeAction.practice:
        await _openMenu(_MenuAction.today);
      case HomeAction.meditate:
        await _openMenu(_MenuAction.meditation);
      case HomeAction.meetings:
        await _openMenu(_MenuAction.meetings);
      case HomeAction.stepStudy:
        await _openMenu(_MenuAction.stepStudy);
      case HomeAction.graph:
        await _openMenu(_MenuAction.graph);
      case HomeAction.saved:
        await _openMenu(_MenuAction.saved);
      case HomeAction.memory:
        await showAppSheet(context, const MemorySheet(), initialSize: 0.9);
      case HomeAction.tracker:
        await showTrackerEditor(context, ref);
      case HomeAction.conversations:
        await _openConversations();
      case HomeAction.settings:
        await _openMenu(_MenuAction.settings);
    }
  }

  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _inputFocus = FocusNode();

  /// Bare focus node consumed by the composer's KeyboardListener. It does not
  /// steal focus — KeyboardListener nodes are transparent pass-throughs — it
  /// just says "forward key events here while the text field (a child of it
  /// in the focus tree) is focused".
  final FocusNode _keyboardFocus = FocusNode();
  late final AppTts _tts;

  /// Queued photo attachments as `data:image/...;base64,...` URLs.
  final List<String> _pendingImages = [];

  /// Mic voice input (record → on-device sherpa-onnx ASR → fill the input box).
  final AudioRecorder _recorder = AudioRecorder();
  bool _isRecording = false;
  bool _isTranscribing = false;

  /// Id of the message currently being read aloud (null = none).
  String? _speakingId;

  /// Tracks the last assistant message we auto-read so TTS fires only once.
  String? _autoReadId;

  /// Bumped on new-chat to restart the quiet entrance and idle clock.
  int _starterGeneration = 0;

  @override
  void initState() {
    super.initState();
    _tts = ref.read(appTtsProvider);
    _tts.onDone = _onTtsDone;
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    _inputFocus.dispose();
    _keyboardFocus.dispose();
    _recorder.dispose();
    _tts.onDone = null;
    _tts.stop();
    super.dispose();
  }

  void _onTtsDone() {
    if (mounted) setState(() => _speakingId = null);
  }

  // ── Sending ───────────────────────────────────────────────────────────────

  /// Composer key handling: Enter (and numpad Enter) sends on web/desktop,
  /// Shift+Enter inserts a newline. IME-composition input (e.g. Asian
  /// keyboards' candidates) is left alone so Enter can confirm a candidate.
  void _composerKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return;
    if (!kIsWeb) {
      // Touch keyboards: key events from soft keyboards are unreliable;
      // the newline action + send button is the contract there.
      return;
    }
    // Enter during IME composition must not send (candidate confirmation).
    if (_input.value.composing != TextRange.empty) return;
    final key = event.physicalKey;
    if (key == PhysicalKeyboardKey.enter ||
        key == PhysicalKeyboardKey.numpadEnter) {
      final isShift =
          HardwareKeyboard.instance.isShiftPressed ||
          HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isAltPressed ||
          HardwareKeyboard.instance.isMetaPressed;
      if (!isShift) {
        _send();
      }
    }
  }

  Future<void> _send([String? text]) async {
    final value = (text ?? _input.text).trim();
    final images = List<String>.from(_pendingImages);
    if (value.isEmpty && images.isEmpty) return;
    final state = ref.read(chatNotifierProvider);
    if (state.isSending) return;

    if (widget.dayHomeEnabled) setState(() => _homeDestination = 1);
    _input.clear();
    if (_pendingImages.isNotEmpty) setState(() => _pendingImages.clear());
    FocusScope.of(context).unfocus();

    // Fire and forget; the notifier folds the SSE stream into state.
    unawaited(
      ref
          .read(chatNotifierProvider.notifier)
          .sendMessage(value, images: images),
    );
    _scrollToBottomSoon();
  }

  void _scrollToBottomSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  void _onInputChanged(String _) {
    setState(() {}); // refresh send-button enabled state
  }

  // ── Scan / OCR ──────────────────────────────────────────────────────────────

  Future<void> _scanText() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final text = await scanTextFromCamera();
      if (text == null) return;
      if (text.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('No text found in the image.')),
        );
        return;
      }
      final existing = _input.text.trim();
      _input.text = existing.isEmpty ? text : '$existing $text';
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
      _inputFocus.requestFocus();
    } on PlatformException catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e.code.contains('access_denied')
                ? 'Camera access is turned off for Sobriety Copilot. You can '
                    'enable it in your device Settings.'
                : 'Could not scan text — please try again.',
          ),
        ),
      );
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Could not scan text — please try again.'),
        ),
      );
    }
  }

  // ── Photo attachments ────────────────────────────────────────────────────────

  /// Attach menu: take/choose a photo (sent to the model), or scan text (OCR
  /// into the input box).
  Future<void> _showAttachSheet() async {
    final action = await showAppSheet<String>(
      context,
      Builder(
        builder:
            (ctx) => AppSheet(
              header: const SheetHeader(
                icon: AppIcons.attach,
                title: 'Add to your message',
              ),
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.xs,
                AppSpacing.sm,
                AppSpacing.lg,
              ),
              children: [
                if (supportsCameraAndOcr)
                  ListTile(
                    leading: const Icon(Icons.photo_camera_outlined),
                    title: const Text('Take a photo'),
                    subtitle: const Text('Ask about what the photo shows'),
                    onTap: () => Navigator.pop(ctx, 'camera'),
                  ),
                ListTile(
                  leading: const Icon(Icons.photo_library_outlined),
                  title: const Text('Choose a photo'),
                  onTap: () => Navigator.pop(ctx, 'gallery'),
                ),
                if (supportsCameraAndOcr)
                  ListTile(
                    leading: const Icon(Icons.document_scanner_outlined),
                    title: const Text('Scan text'),
                    subtitle: const Text('Read text from a page into the box'),
                    onTap: () => Navigator.pop(ctx, 'scan'),
                  ),
              ],
            ),
      ),
      fitContent: true,
    );
    switch (action) {
      case 'camera':
        await _pickImage(ImageSource.camera);
        break;
      case 'gallery':
        await _pickImage(ImageSource.gallery);
        break;
      case 'scan':
        await _scanText();
        break;
    }
  }

  Future<bool> _pickImage(ImageSource source) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (_pendingImages.length >= 4) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Up to 4 photos at a time.')),
        );
        return false;
      }
      final picker = ImagePicker();
      final file = await picker.pickImage(
        source: source,
        maxWidth: 1600,
        imageQuality: 82,
      );
      if (file == null) return false;
      final bytes = await file.readAsBytes();
      final ext = file.path.split('.').last.toLowerCase();
      final mime = ext == 'png' ? 'image/png' : 'image/jpeg';
      final dataUrl = 'data:$mime;base64,${base64Encode(bytes)}';
      if (!mounted) return false;
      setState(() => _pendingImages.add(dataUrl));
      return true;
    } on PlatformException catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e.code.contains('access_denied')
                ? 'Camera or photo access is turned off for Sobriety Copilot. '
                    'You can enable it in your device Settings.'
                : 'Could not attach photo — please try again.',
          ),
        ),
      );
      return false;
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Could not attach photo — please try again.'),
        ),
      );
      return false;
    }
  }

  // ── Mic voice input (local transcription via gemma) ──────────────────────────

  Future<void> _toggleMic() async {
    if (_isTranscribing) return;
    if (_isRecording) {
      await _finishRecording();
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    // Dictation is fully on-device; without the model installed the mic can't
    // produce text, so point at the download instead of asking for mic access.
    if (ref.read(asrManagerProvider.notifier).installedDir() == null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Voice dictation runs entirely on this device. Download the '
            'dictation model in Settings → Private Mode to use the mic.',
          ),
        ),
      );
      return;
    }
    try {
      if (!await _recorder.hasPermission()) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'Microphone access is turned off for Sobriety Copilot. You can '
              'enable it in your device Settings.',
            ),
          ),
        );
        return;
      }
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.wav';
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: 16000,
          numChannels: 1,
        ),
        path: path,
      );
      if (!mounted) return;
      setState(() => _isRecording = true);
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Could not start recording — please try again.'),
        ),
      );
    }
  }

  Future<void> _finishRecording() async {
    final messenger = ScaffoldMessenger.of(context);
    String? path;
    try {
      path = await _recorder.stop();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _isRecording = false);
    if (path == null) return;
    setState(() => _isTranscribing = true);
    try {
      // Fully on-device — audio never leaves the phone. The mic button is
      // gated on the model being installed, so asrDir is normally non-null.
      final asrDir = ref.read(asrManagerProvider.notifier).installedDir();
      if (asrDir == null) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'Voice dictation runs entirely on this device. Download the '
              'dictation model in Settings → Private Mode to use the mic.',
            ),
          ),
        );
        return;
      }
      final text = await transcribeWavFile(wavPath: path, modelDir: asrDir);
      if (!mounted) return;
      if (text.isNotEmpty) {
        final existing = _input.text.trim();
        _input.text = existing.isEmpty ? text : '$existing $text';
        _input.selection = TextSelection.collapsed(offset: _input.text.length);
        _inputFocus.requestFocus();
        _onInputChanged(_input.text);
      } else {
        messenger.showSnackBar(
          const SnackBar(content: Text("Didn't catch that — try again.")),
        );
      }
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Could not transcribe that — please try again.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _isTranscribing = false);
    }
  }

  // ── Text-to-speech ───────────────────────────────────────────────────────────

  String _cleanForTts(String text) {
    if (text.isEmpty) return '';
    var out = text;
    out = out.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
    out = out.replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m[1]!);
    out = out.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), ' ');
    out = out.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!);
    out = out.replaceAll(RegExp(r'(\*\*\*|___|\*\*|__|\*|_|~~)'), '');
    out = out.replaceAll(RegExp(r'^\s{0,3}#{1,6}\s+', multiLine: true), '');
    out = out.replaceAll(RegExp(r'^\s{0,3}>\s?', multiLine: true), '');
    out = out.replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '');
    out = out.replaceAll(RegExp(r'^\s*\d+\.\s+', multiLine: true), '');
    out = out.replaceAll(RegExp(r'<\/?[a-zA-Z][^>]*>'), ' ');
    out = out.replaceAll(RegExp(r'\s+'), ' ').trim();
    return out;
  }

  Future<void> _toggleSpeak(ChatMessage m) async {
    if (_speakingId == m.id) {
      await _tts.stop();
      setState(() => _speakingId = null);
      return;
    }
    final cleaned = _cleanForTts(m.text);
    if (cleaned.isEmpty) return;
    setState(() => _speakingId = m.id);
    await _tts.speak(cleaned);
  }

  Future<void> _maybeAutoRead(ChatState next, bool ttsEnabled) async {
    if (!ttsEnabled || next.isMeetingMode || next.messages.isEmpty) return;
    final last = next.messages.last;
    if (!last.isAssistant ||
        last.isStreaming ||
        last.isError ||
        last.text.trim().isEmpty) {
      return;
    }
    if (_autoReadId == last.id) return;
    _autoReadId = last.id;
    await _toggleSpeak(last);
  }

  // ── At a Meeting & Quiet Meeting Notes ───────────────────────────────────────

  Future<void> _openMeetingCompanion() async {
    final choice = await showAppSheet<MeetingCompanionChoice>(
      context,
      const MeetingCompanionSheet(),
      initialSize: 0.78,
    );
    if (choice == null || !mounted) return;
    final notifier = ref.read(chatNotifierProvider.notifier);
    switch (choice.kind) {
      case 'jot_note':
        await _jotMeetingNote();
        return;
      case 'snap_camera':
      case 'snap_gallery':
        await _tts.stop();
        notifier.setMode('meeting', meetingTopic: 'Meeting reading');
        if (widget.dayHomeEnabled) setState(() => _homeDestination = 1);
        final ok = await _pickImage(
          choice.kind == 'snap_camera'
              ? ImageSource.camera
              : ImageSource.gallery,
        );
        if (ok && mounted) {
          await _send('');
        }
        return;
      case 'meeting':
      case 'chair':
        await _tts.stop();
        notifier.setMode(choice.kind, meetingTopic: choice.topic);
        if (widget.dayHomeEnabled) setState(() => _homeDestination = 1);
        if (choice.prompt != null && choice.prompt!.isNotEmpty) {
          await _send(choice.prompt);
        }
        return;
    }
  }

  Future<void> _jotMeetingNote() async {
    final topic = ref.read(chatNotifierProvider).meetingTopic;
    final text = await promptJotMeetingNote(context, topic: topic);
    if (text == null || text.isEmpty || !mounted) return;
    await ref
        .read(meetingNotesProvider.notifier)
        .addNote(text, topic: topic);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Note saved quietly for after the meeting'),
        duration: Duration(seconds: 3),
        persist: false,
      ),
    );
  }

  Future<void> _openMeetingNotes() async {
    final topic = ref.read(chatNotifierProvider).meetingTopic;
    await showAppSheet(
      context,
      MeetingNotesSheet(
        activeTopic: topic,
        onUnpack: _unpackMeetingNotes,
      ),
      initialSize: 0.75,
    );
  }

  Future<void> _unpackMeetingNotes(List<MeetingNote> notes) async {
    if (notes.isEmpty) return;
    final notifier = ref.read(chatNotifierProvider.notifier);
    notifier.startNew(mode: 'chat');
    if (widget.dayHomeEnabled) setState(() => _homeDestination = 1);
    final prompt = buildMeetingUnpackPrompt(notes);
    await ref
        .read(meetingNotesProvider.notifier)
        .markUnpacked(notes.map((n) => n.id));
    await _send(prompt);
  }

  Widget _buildMeetingBanner(ChatState chat, int pendingNotes) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isChair = chat.mode == 'chair';
    final label =
        isChair ? 'Chairing prep' : 'At a meeting · Audio muted';
    return Material(
      color: cs.secondaryContainer.withValues(alpha: 0.55),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        child: Row(
          children: [
            Icon(
              isChair ? Icons.record_voice_over_outlined : Icons.volume_off_outlined,
              size: 16,
              color: cs.onSecondaryContainer,
            ),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Text(
                chat.meetingTopic != null && chat.meetingTopic!.isNotEmpty
                    ? '$label · ${chat.meetingTopic}'
                    : label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton.icon(
              icon: const Icon(Icons.edit_note_outlined, size: 15),
              label: Text(pendingNotes > 0 ? 'Notes ($pendingNotes)' : 'Jot note'),
              style: TextButton.styleFrom(
                foregroundColor: cs.onSecondaryContainer,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              onPressed: pendingNotes > 0 ? _openMeetingNotes : _jotMeetingNote,
            ),
            IconButton(
              icon: Icon(
                Icons.menu_book_outlined,
                size: 18,
                color: cs.onSecondaryContainer,
              ),
              tooltip: 'Meeting topics',
              visualDensity: VisualDensity.compact,
              onPressed: _openMeetingCompanion,
            ),
            IconButton(
              icon: Icon(
                Icons.close,
                size: 18,
                color: cs.onSecondaryContainer,
              ),
              tooltip: 'Exit meeting mode',
              visualDensity: VisualDensity.compact,
              onPressed: () {
                HapticFeedback.selectionClick();
                ref.read(chatNotifierProvider.notifier).exitMeetingMode();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMeetingUnpackChip(List<MeetingNote> pendingNotes, ChatState chat) {
    if (chat.isMeetingMode || pendingNotes.isEmpty) {
      return const SizedBox.shrink();
    }
    final count = pendingNotes.length;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ActionChip(
            avatar: Icon(Icons.edit_note_outlined, size: 16, color: cs.primary),
            label: Text(
              'Unpack $count meeting ${count == 1 ? 'note' : 'notes'}',
              style: theme.textTheme.bodySmall,
            ),
            onPressed: () => _unpackMeetingNotes(pendingNotes),
          ),
          IconButton(
            icon: Icon(
              Icons.list_alt_outlined,
              size: 18,
              color: cs.onSurfaceVariant,
            ),
            tooltip: 'View meeting notes',
            visualDensity: VisualDensity.compact,
            onPressed: _openMeetingNotes,
          ),
        ],
      ),
    );
  }

  Widget _buildToneQuickButton(AppConfig config, {bool iconOnly = false}) {
    final theme = Theme.of(context);
    final current = kTones.firstWhere(
      (t) => t.id == config.tone,
      orElse: () => kTones.first,
    );
    final items = <PopupMenuEntry<String>>[
      for (final t in kTones)
        PopupMenuItem<String>(
          value: t.id,
          child: Row(
            children: [
              Icon(
                t.id == current.id ? Icons.check : Icons.chat_bubble_outline,
                size: 16,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(t.label, style: theme.textTheme.bodyMedium),
                    Text(
                      t.desc,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
    ];
    if (iconOnly) {
      return PopupMenuButton<String>(
        icon: const Icon(Icons.tune),
        tooltip: 'Response style: ${current.label}',
        initialValue: current.id,
        onSelected: (toneId) {
          HapticFeedback.selectionClick();
          ref.read(appConfigProvider.notifier).setTone(toneId);
        },
        itemBuilder: (_) => items,
      );
    }
    return PopupMenuButton<String>(
      tooltip: 'Response style',
      initialValue: current.id,
      onSelected: (toneId) {
        HapticFeedback.selectionClick();
        ref.read(appConfigProvider.notifier).setTone(toneId);
      },
      itemBuilder: (_) => items,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.tune,
              size: 14,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 4),
            Text(
              current.label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Sheets / menu ─────────────────────────────────────────────────────────────

  Future<void> _openMenu(_MenuAction action) async {
    switch (action) {
      case _MenuAction.today:
        await showAppSheet(context, const TodaySheet(), initialSize: 0.9);
      case _MenuAction.meditation:
        await showAppSheet(context, const MeditationSheet());
      case _MenuAction.saved:
        await showAppSheet(context, const SavedPassagesSheet());
      case _MenuAction.graph:
        final navigator = Navigator.of(context);
        await navigator.push(
          MaterialPageRoute(
            builder:
                (_) => ConceptGraphScreen(
                  onResearch: (prompt) => _send(prompt),
                  // Older server without the concept graph: use the topic graph.
                  onUnsupported:
                      () => navigator.pushReplacement(
                        MaterialPageRoute(
                          builder:
                              (_) => RagGraphScreen(
                                initialQuery: '',
                                onSelectPrompt: (prompt) => _send(prompt),
                              ),
                        ),
                      ),
                ),
          ),
        );
      case _MenuAction.meetings:
        // Map + results want the full screen.
        await showAppSheet(context, const MeetingsSheet(), initialSize: 0.95);
      case _MenuAction.stepStudy:
        await showAppSheet(
          context,
          StepStudySheet(
            onAskCopilot: (prompt) {
              setState(() => _homeDestination = 1);
              unawaited(_send(prompt));
            },
          ),
          initialSize: 0.95,
        );
      case _MenuAction.crisis:
        await CrisisSheet.show(context);
      case _MenuAction.altRecovery:
        await showAppSheet(
          context,
          const AltRecoverySheet(),
          fitContent: true,
        );
      case _MenuAction.settings:
        await showAppSheet(context, const SettingsSheet(), initialSize: 0.9);
      case _MenuAction.about:
        await showAppSheet(context, const AboutSheet());
    }
  }

  Future<void> _openConversations() async {
    _closeReader();
    if (widget.dayHomeEnabled) setState(() => _homeDestination = 1);
    await showAppSheet(context, const ConversationsSheet());
  }

  void _newChat() {
    ref.read(chatNotifierProvider.notifier).startNew();
    _input.clear();
    // Remount the starter view so a fresh hand of suggestions is drawn —
    // tapping the title / new-conversation repeatedly cycles the rotation.
    setState(() {
      _starterGeneration++;
      _readingSource = null;
      if (widget.dayHomeEnabled) _homeDestination = 1;
    });
  }

  // ── Source detail ────────────────────────────────────────────────────────────

  Future<void> _showSourceDetail(Source source, List<Source> allSources) async {
    FocusScope.of(context).unfocus();
    setState(() {
      _readingSource = source;
      _readingSources = allSources.isEmpty ? [source] : allSources;
      _readingGeneration++;
    });
  }

  Future<void> _openUrl(String url) async {
    final messenger = ScaffoldMessenger.of(context);
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not open the link.')),
      );
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(appConfigProvider);
    final chat = ref.watch(chatNotifierProvider);
    final memoryEnabled = ref.watch(memoryEnabledProvider);
    final memory = ref.watch(personalMemoryProvider);
    final allMeetingNotes = ref.watch(meetingNotesProvider);
    final pendingMeetingNotes =
        allMeetingNotes.where((n) => !n.unpacked).toList();

    // Auto-scroll + auto-read on new content.
    ref.listen<ChatState>(chatNotifierProvider, (prev, next) {
      _scrollToBottomSoon();
      _maybeAutoRead(next, config.ttsEnabled);
    });

    // The web host reserves 24px for its fixed footer. Give the bottom
    // navigation real layout space above it instead of clipping its labels.
    return Padding(
      padding: EdgeInsets.only(bottom: widget.dayHomeEnabled && kIsWeb ? 24 : 0),
      child: Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.menu),
          tooltip: 'Conversations',
          onPressed: _openConversations,
        ),
        title: GestureDetector(
          onTap: widget.dayHomeEnabled ? null : _newChat,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Flexible(
                child: Text('Sobriety Copilot', overflow: TextOverflow.fade),
              ),
              if (ref.watch(privateModeActiveProvider)) ...[
                const SizedBox(width: AppSpacing.sm),
                Tooltip(
                  message:
                      'Private Mode — answering on this phone. Nothing leaves the device.',
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: () => _openMenu(_MenuAction.settings),
                    child: const StatusTag(
                      'Private',
                      icon: AppIcons.privateMode,
                      tone: AppTone.info,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (widget.dayHomeEnabled)
            IconButton(
              icon: const Icon(AppIcons.crisis),
              tooltip: 'Support & crisis resources',
              onPressed: () => _openMenu(_MenuAction.crisis),
            ),
          if (!widget.dayHomeEnabled)
            IconButton.filledTonal(
              icon: const Icon(AppIcons.graph),
              tooltip: 'Knowledge Graph',
              onPressed: () => _openMenu(_MenuAction.graph),
            ),
          IconButton(
            icon: const Icon(Icons.add_comment_outlined),
            tooltip: 'New conversation',
            onPressed: _newChat,
          ),
          PopupMenuButton<_MenuAction>(
            onSelected: _openMenu,
            tooltip: 'Show menu',
            itemBuilder:
                (context) => [
                  for (final item in _kMenuItems)
                    PopupMenuItem(
                      value: item.action,
                      child: ListTile(
                        leading: Icon(item.icon),
                        title: Text(item.label),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                ],
          ),
        ],
      ),
      bottomNavigationBar:
          widget.dayHomeEnabled
              ? NavigationBar(
                selectedIndex: _homeDestination,
                onDestinationSelected: (index) {
                  FocusScope.of(context).unfocus();
                  setState(() {
                    _homeDestination = index;
                    _readingSource = null;
                  });
                },
                destinations: const [
                  NavigationDestination(
                    icon: Icon(AppIcons.today),
                    label: 'Today',
                  ),
                  NavigationDestination(
                    icon: Icon(AppIcons.conversations),
                    label: 'Chat',
                  ),
                  NavigationDestination(
                    icon: Icon(AppIcons.source),
                    label: 'Library',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.person_outline),
                    label: 'You',
                  ),
                ],
              )
              : null,
      body: AdaptiveReadingWorkspace(
        onClose: _closeReader,
        reader: _readingSource == null ? null : Padding(
          padding: const EdgeInsets.only(top: AppSpacing.md),
          child: _SourceDetailSheet(
            key: ValueKey(_readingGeneration),
            initialSource: _readingSource!,
            allSources: _readingSources,
            baseUrl: config.baseUrl,
            savedNotifier: ref.read(savedPassagesProvider.notifier),
            onClose: _closeReader,
          ),
        ),
        child: IndexedStack(
        index: !widget.dayHomeEnabled || _homeDestination == 1 ? 1 : 0,
        children: [
          if (widget.dayHomeEnabled)
            DayHome(destination: _homeDestination, onAction: _homeAction)
          else
            const SizedBox.shrink(),
          if (chat.isEmpty)
            EmptyChatLanding(
              key: ValueKey(_starterGeneration),
              controller: _input,
              active: !widget.dayHomeEnabled || _homeDestination == 1,
              prompts: kEvergreenPrompts,
              loadPrompts: (count, shown) => pickStarterPrompts(
                ref.read(sharedPreferencesProvider),
                count: count,
                excludePrompts: shown,
                // Public graph-catalog discovery only; do not derive prompts
                // from private memory or inferred personal health interests.
              ),
              onPick: (prompt) {
                final current = ref.read(chatNotifierProvider);
                if (!current.isEmpty || current.isSending || _input.text.trim().isNotEmpty) return;
                unawaited(recordStarterPromptTapped(ref.read(sharedPreferencesProvider), prompt));
                unawaited(_send(prompt));
              },
              composer: _buildEmptyComposer(),
              footer: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildMeetingUnpackChip(pendingMeetingNotes, chat),
                  if (_resumeChipCandidate(
                        memoryEnabled,
                        memory,
                        chat.resumedThread,
                      )
                      case final thread?)
                    TextButton.icon(
                      icon: const Icon(Icons.history, size: 18),
                      label: Text(
                        'Continue: ${thread.title}',
                        textAlign: TextAlign.center,
                      ),
                      onPressed: () => _resumeFromThread(thread),
                    ),
                  _buildMemoryHint(
                    memoryEnabled: memoryEnabled,
                    memory: memory,
                  ),
                ],
              ),
            )
          else
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 800),
                child: LayoutBuilder(builder: (context, space) => Column(
                  children: [
                    if (chat.isMeetingMode)
                      _buildMeetingBanner(chat, pendingMeetingNotes.length),
                    Expanded(child: _buildMessageList(chat, config)),
                    ConstrainedBox(
                      // Keep controls reachable at large text sizes while the
                      // keyboard or a fold leaves little vertical space.
                      constraints: BoxConstraints(maxHeight: space.maxHeight * .65),
                      child: SingleChildScrollView(
                        child: Column(children: [
                          _buildMeetingUnpackChip(pendingMeetingNotes, chat),
                          _buildMemoryHint(
                            memoryEnabled: memoryEnabled,
                            memory: memory,
                          ),
                          _buildInputBar(chat, config),
                        ]),
                      ),
                    ),
                  ],
                )),
              ),
            ),
        ],
      ),
      ),
      ),
    );
  }

  bool _shouldShowSmsNudge(ChatState chat, AppConfig config) {
    if (chat.isSending) return false;
    final hasAssistantReply = chat.messages.any(
      (m) => m.isAssistant && !m.isError && m.text.trim().isNotEmpty,
    );
    if (!hasAssistantReply) return false;
    if (config.privateMode || ref.watch(privateModeActiveProvider)) {
      return false;
    }
    final prefs = ref.read(sharedPreferencesProvider);
    if (isLocalSmsSubscriptionEnabled(prefs)) return false;
    if (prefs.getBool(kSmsNudgeDismissedKey) ?? false) return false;
    return true;
  }

  Future<void> _openSmsOptInFromNudge() async {
    await showAppSheet(context, const SmsSubscriptionSheet());
    if (mounted) setState(() {});
  }

  Future<void> _dismissSmsNudge() async {
    await ref.read(sharedPreferencesProvider).setBool(kSmsNudgeDismissedKey, true);
    if (mounted) setState(() {});
  }

  Widget _buildMessageList(ChatState chat, AppConfig config) {
    final showSmsNudge = _shouldShowSmsNudge(chat, config);
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      itemCount: chat.messages.length + (showSmsNudge ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == chat.messages.length) {
          return Padding(
            padding: const EdgeInsets.only(
              top: AppSpacing.md,
              bottom: AppSpacing.sm,
            ),
            child: SmsOptInNudgeCard(
              onSetup: _openSmsOptInFromNudge,
              onDismiss: _dismissSmsNudge,
            ),
          );
        }
        final m = chat.messages[index];
        final isLast = index == chat.messages.length - 1;
        return _MessageBubble(
          key: ValueKey(m.id),
          message: m,
          showThinking: config.showThinking,
          ttsEnabled: config.ttsEnabled,
          isSpeaking: _speakingId == m.id,
          showRetry: isLast && m.isAssistant && m.isError,
          onSpeak: () => _toggleSpeak(m),
          onCopy: () => _copy(m.text),
          onRetry: () => ref.read(chatNotifierProvider.notifier).retryLast(),
          onRemember: (normalized) => _remember(m.text, normalized),
          onSourceTap:
              (source, allSources) => _showSourceDetail(source, allSources),
          onFollowup: _send,
          onLinkTap: _openUrl,
        );
      },
    );
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Copied')));
    }
  }

  Future<void> _remember(String rawText, String normalized) async {
    HapticFeedback.selectionClick();
    final messenger = ScaffoldMessenger.of(context);
    // FR11.4: a lingering confirmation bar can block the long-press menu in
    // a lane it overlays — start every Remember flow fresh.
    messenger.clearSnackBars();
    final text = await promptRememberFact(context, prefilled: normalized);
    if (text == null || text.isEmpty || !mounted) return;
    final convId = ref.read(chatNotifierProvider).conversationId ?? 'manual';
    final added = await ref
        .read(personalMemoryProvider.notifier)
        .addFact(text, convId);
    if (!mounted) return;
    // FR11.4: dismiss-before-show so a repeat save REPLACES the old bar
    // instead of queueing behind it, and give it a fixed 4s window (Flutter's
    // auto-dismiss pauses while the pointer hovers the bar, which on web sits
    // right over the composer row's Remember button).
    messenger.clearSnackBars();
    if (added == null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Already in your memory'),
          duration: Duration(seconds: 4),
          persist: false,
        ),
      );
      return;
    }
    messenger.showSnackBar(
      SnackBar(
        content: const Text('Saved to your memory'),
        duration: const Duration(seconds: 4),
        // Vendored Flutter defaults persist to TRUE when an action is set,
        // which stranded this bar over the composer's Remember button on web
        // (no close icon, no swipe) — FR11.4.
        persist: false,
        action: SnackBarAction(
          label: 'UNDO',
          onPressed: () async {
            await ref
                .read(personalMemoryProvider.notifier)
                .removeFact(added.id);
          },
        ),
      ),
    );
  }

  // ── FR11 Wave C: memory resume chip + inline memory hint ────────────────────

  /// The MOST-RECENT unresolved thread, when the chip should show: memory
  /// enabled, no thread already resumed in this chat, and at least one open
  /// thread. Returns exactly one thread or null (chip hidden).
  MemoryThread? _resumeChipCandidate(
    bool memoryEnabled,
    PersonalMemory memory,
    ThreadRef? resumedThread,
  ) {
    if (!memoryEnabled) return null;
    if (resumedThread != null) return null;
    MemoryThread? best;
    for (final t in memory.threads) {
      if (t.resolved || t.title.trim().isEmpty) continue;
      if (best == null || t.updatedAt.isAfter(best.updatedAt)) best = t;
    }
    return best;
  }

  /// Chip / card resume action: seed a NEW chat that carries the thread
  /// (startNew -> resumeThread -> send the resume prompt as message #1).
  void _resumeFromThread(MemoryThread thread) {
    final notifier = ref.read(chatNotifierProvider.notifier);
    notifier.startNew();
    notifier.resumeThread(thread);
    // Fire and forget, mirroring _send().
    unawaited(
      notifier.sendMessage(
        resumePromptFor(
          ThreadRef(
            title: thread.title,
            lastDetail: thread.lastDetail,
            updatedAt: thread.updatedAt,
            resolved: thread.resolved,
          ),
        ),
      ),
    );
    _input.clear();
    _scrollToBottomSoon();
  }

  /// Subtle one-line hint above the input when there is anything to inject:
  /// "Personal memory on · (n) things remembered · manage".
  /// Renders NOTHING when memory is off OR has nothing meaningful.
  Widget _buildMemoryHint({
    required bool memoryEnabled,
    required PersonalMemory memory,
  }) {
    if (!memoryEnabled) return const SizedBox.shrink();
    final threadCount =
        memory.threads
            .where((t) => !t.resolved && t.title.trim().isNotEmpty)
            .length;
    final n =
        memory.profile.triggers.length +
        (memory.profile.goal?.trim().isEmpty ?? true ? 0 : 1) +
        memory.facts.length +
        threadCount;
    if (n == 0) return const SizedBox.shrink(); // no visual noise
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      child: InkWell(
        onTap: () => showAppSheet(context, const MemorySheet(), initialSize: 0.9),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: 2,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                AppIcons.memory,
                size: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Text(
                  'Personal memory on · $n things remembered · manage',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyComposer() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      key: const ValueKey('empty-chat-composer'),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .7)),
        boxShadow: [
          BoxShadow(
            color: colors.shadow.withValues(
              alpha: theme.brightness == Brightness.dark ? .14 : .045,
            ),
            blurRadius: 40,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_pendingImages.isNotEmpty) _buildAttachmentPreview(theme),
          KeyboardListener(
            focusNode: _keyboardFocus,
            onKeyEvent: _composerKeyEvent,
            child: TextField(
              controller: _input,
              focusNode: _inputFocus,
              minLines: 2,
              maxLines: 5,
              style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
              textInputAction: kIsWeb
                  ? TextInputAction.done
                  : TextInputAction.newline,
              onChanged: _onInputChanged,
              decoration: InputDecoration(
                hintText: _isRecording ? 'Listening…' : 'What’s on your mind?',
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              ),
            ),
          ),
          Row(
            children: [
              IconButton(
                icon: const Icon(AppIcons.attach),
                tooltip: 'Attach a photo or scan text',
                onPressed: _showAttachSheet,
              ),
              if (supportsMicInput)
                _isTranscribing
                    ? const SizedBox(
                        width: 48,
                        height: 48,
                        child: Padding(
                          padding: EdgeInsets.all(14),
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : IconButton(
                        icon: Icon(_isRecording ? Icons.stop : Icons.mic_none),
                        color: _isRecording ? colors.error : null,
                        tooltip: _isRecording
                            ? 'Stop recording'
                            : 'Voice input',
                        onPressed: _toggleMic,
                      ),
              IconButton(
                icon: const Icon(Icons.menu_book_outlined),
                tooltip: 'At a meeting',
                onPressed: _openMeetingCompanion,
              ),
              _buildToneQuickButton(
                ref.read(appConfigProvider),
                iconOnly: true,
              ),
              const Spacer(),
              IconButton.filled(
                icon: const Icon(Icons.arrow_upward_rounded),
                tooltip: 'Send',
                onPressed:
                    _input.text.trim().isNotEmpty || _pendingImages.isNotEmpty
                    ? () => _send()
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInputBar(ChatState chat, AppConfig config) {
    final theme = Theme.of(context);
    final hasText = _input.text.trim().isNotEmpty;
    final canSend = hasText || _pendingImages.isNotEmpty;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppSpacing.sm,
          AppSpacing.sm,
          AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border(
            top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.5)),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_pendingImages.isNotEmpty) _buildAttachmentPreview(theme),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  icon: const Icon(AppIcons.attach),
                  tooltip: 'Attach a photo or scan text',
                  onPressed: _showAttachSheet,
                ),
                if (supportsMicInput)
                  _isTranscribing
                      ? const IconButton(
                        onPressed: null,
                        icon: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                      : IconButton(
                        icon: Icon(_isRecording ? Icons.stop : Icons.mic_none),
                        color: _isRecording ? theme.colorScheme.error : null,
                        tooltip:
                            _isRecording ? 'Stop recording' : 'Voice input',
                        onPressed: _toggleMic,
                      ),
                Expanded(
                  // Enter sends on desktop/web (Shift+Enter = newline), as
                  // expected for a desktop chat composer. Touch keyboards
                  // keep the default newline action (their key events are
                  // unreliable); mobile users send via the send button.
                  child: KeyboardListener(
                    focusNode: _keyboardFocus,
                    onKeyEvent: _composerKeyEvent,
                    child: TextField(
                    controller: _input,
                    focusNode: _inputFocus,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: kIsWeb
                        ? TextInputAction.done
                        : TextInputAction.newline,
                    onChanged: _onInputChanged,
                    decoration: InputDecoration(
                      hintText:
                          _isRecording
                              ? 'Listening…'
                              : 'Ask about recovery, share what is going on...',
                      filled: true,
                      fillColor: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.5),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                          AppSpacing.radiusLg,
                        ),
                        borderSide: BorderSide.none,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.lg,
                        vertical: AppSpacing.md,
                      ),
                    ),
                  ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                chat.isSending
                    ? IconButton.filled(
                      icon: const Icon(Icons.stop),
                      tooltip: 'Stop',
                      onPressed:
                          () => ref.read(chatNotifierProvider.notifier).stop(),
                    )
                    : IconButton.filled(
                      icon: const Icon(Icons.send),
                      tooltip: 'Send',
                      onPressed: canSend ? () => _send() : null,
                    ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                TextButton.icon(
                  icon: const Icon(Icons.menu_book_outlined, size: 14),
                  label: const Text('At a meeting'),
                  style: TextButton.styleFrom(
                    foregroundColor:
                        chat.isMeetingMode
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurfaceVariant,
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(
                      vertical: 4,
                      horizontal: 8,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: theme.textTheme.bodySmall,
                  ),
                  onPressed: _openMeetingCompanion,
                ),
                TextButton.icon(
                  icon: const Icon(AppIcons.meetings, size: 14),
                  label: const Text('Find a meeting'),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.onSurfaceVariant,
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(
                      vertical: 4,
                      horizontal: 8,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: theme.textTheme.bodySmall,
                  ),
                  onPressed: () => _openMenu(_MenuAction.meetings),
                ),
                TextButton.icon(
                  icon: const Icon(AppIcons.today, size: 14),
                  label: const Text('Today'),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.onSurfaceVariant,
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(
                      vertical: 4,
                      horizontal: 8,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: theme.textTheme.bodySmall,
                  ),
                  onPressed: () => _openMenu(_MenuAction.today),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.bookmark_add_outlined, size: 14),
                  label: const Text('Remember this'),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.onSurfaceVariant,
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(
                      vertical: 4,
                      horizontal: 8,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: theme.textTheme.bodySmall,
                  ),
                  onPressed: () async {
                    HapticFeedback.selectionClick();
                    // FR11.2: suggestion mode — prefill from what the model
                    // thinks this conversation is worth remembering, falling
                    // back to the composer text. Best-effort: any failure ->
                    // the plain empty editable field.
                    final convState = ref.read(chatNotifierProvider);
                    final inputText = normalizeRememberPrefill(_input.text);
                    Future<String?> Function()? suggester;
                    final turns = <ChatMessage>[
                      for (final m in convState.messages)
                        if ((m.isUser || m.isAssistant) &&
                            !m.isError &&
                            m.text.trim().isNotEmpty)
                          m,
                    ];
                    if (turns.length >= 2) {
                      final transcript = turns.length <= kDistillWindowTurns
                          ? turns
                          : turns.sublist(turns.length - kDistillWindowTurns);
                      final memory = ref.read(personalMemoryProvider);
                      final digest = <String, dynamic>{
                        'facts': [
                          for (final f in memory.facts.reversed.take(20)) f.text,
                        ],
                        'threads': [
                          for (final t in memory.threads)
                            if (!t.resolved) t.title,
                        ],
                      };
                      // Runs CONCURRENTLY with the open dialog (the dialog
                      // awaits it internally); the call site never awaits it.
                      Future<String?> suggest() async {
                        try {
                          final result = await ref
                              .read(distillerProvider)
                              .distill(
                                transcript,
                                existingMemoryDigest: digest,
                                suggestMode: true,
                              );
                          if (result.newFacts.isEmpty) return null;
                          return result.newFacts.first;
                        } catch (_) {
                          return null; // suggestion is best-effort only
                        }
                      }

                      suggester = suggest;
                    }
                    final messenger = ScaffoldMessenger.of(context);
                    // FR11.4: a stale "Saved to your memory" bar parks over
                    // this button (fixed bottom lane, no swipe on desktop)
                    // and both eats the tap targets and queues behind future
                    // bars — dismiss it as soon as the user acts again.
                    messenger.clearSnackBars();
                    final text = await promptRememberFact(
                      context,
                      prefilled: inputText,
                      suggester: suggester,
                    );
                    if (text == null || text.isEmpty || !mounted) return;
                    final convId =
                        ref.read(chatNotifierProvider).conversationId ??
                        'manual';
                    final added = await ref
                        .read(personalMemoryProvider.notifier)
                        .addFact(text, convId);
                    if (!mounted) return;
                    // FR11.4: replace-not-queue on repeat saves, fixed 4s
                    // window (hover pauses the auto-dismiss on web).
                    messenger.clearSnackBars();
                    if (added == null) {
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text('Already in your memory'),
                          duration: Duration(seconds: 4),
                          persist: false,
                        ),
                      );
                    } else {
                      var undone = false;
                      messenger.showSnackBar(
                        SnackBar(
                          content: const Text('Saved to your memory'),
                          duration: const Duration(seconds: 4),
                          // Vendored Flutter: persist defaults to true with an
                          // action -> bar stranded over the Remember button
                          // (FR11.4).
                          persist: false,
                          action: SnackBarAction(
                            label: 'UNDO',
                            onPressed: () {
                              undone = true;
                              ref
                                  .read(personalMemoryProvider.notifier)
                                  .removeFact(added.id);
                            },
                          ),
                        ),
                      );
                      if (undone) return;
                      // Clear the composer only when its current text is
                      // exactly what was saved (the common flow: type it,
                      // remember, send later or not at all).
                      if (_input.text.trim() == inputText) {
                        _input.clear();
                      }
                    }
                  },
                ),
                _buildToneQuickButton(config),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Horizontal strip of queued photo thumbnails, each with a remove button.
  Widget _buildAttachmentPreview(ThemeData theme) {
    return Container(
      height: 72,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _pendingImages.length,
        separatorBuilder: (_, __) => const SizedBox(width: AppSpacing.sm),
        itemBuilder: (ctx, i) {
          final bytes = base64Decode(_pendingImages[i].split(',').last);
          return SizedBox(
            width: 64,
            height: 64,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppSpacing.radius),
                  child: Image.memory(
                    bytes,
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                  ),
                ),
                Positioned(
                  top: -8,
                  right: -8,
                  child: IconButton(
                    iconSize: 20,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    icon: const Icon(Icons.cancel),
                    color: theme.colorScheme.error,
                    tooltip: 'Remove',
                    onPressed: () => setState(() => _pendingImages.removeAt(i)),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Starter / empty state
// ════════════════════════════════════════════════════════════════════════════

class _DenoisingProgress extends StatelessWidget {
  final int step;
  final int total;

  const _DenoisingProgress({required this.step, required this.total});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final percent = total > 0 ? (step + 1) / total : 0.0;
    final cleanPercent = percent.clamp(0.0, 1.0);

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.auto_awesome,
                size: 14,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                'denoising — pass ${step + 1}/$total',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: cleanPercent,
              minHeight: 4,
              backgroundColor: theme.colorScheme.outlineVariant,
              valueColor: AlwaysStoppedAnimation<Color>(theme.colorScheme.primary),
            ),
          ),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Message bubble
// ════════════════════════════════════════════════════════════════════════════

class _MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final bool showThinking;
  final bool ttsEnabled;
  final bool isSpeaking;
  final bool showRetry;
  final VoidCallback onSpeak;
  final VoidCallback onCopy;
  final VoidCallback onRetry;

  /// FR11.1 'Remember this': long-press-to-save affordance, available on
  /// BOTH user and assistant bubbles ([onRemember] receives the
  /// whitespace-normalized prefill; the handler opens the edit dialog).
  final void Function(String normalizedPrefill) onRemember;
  final void Function(Source, List<Source>) onSourceTap;
  final void Function(String) onFollowup;
  final void Function(String) onLinkTap;

  const _MessageBubble({
    super.key,
    required this.message,
    required this.showThinking,
    required this.ttsEnabled,
    required this.isSpeaking,
    required this.showRetry,
    required this.onSpeak,
    required this.onCopy,
    required this.onRetry,
    required this.onRemember,
    required this.onSourceTap,
    required this.onFollowup,
    required this.onLinkTap,
  });

  @override
  Widget build(BuildContext context) {
    if (message.isUser) {
      return _userBubble(context);
    }
    return _assistantBubble(context);
  }

  Widget _userBubble(BuildContext context) {
    final hasImages = message.imageThumbs.isNotEmpty;
    final hasText = message.text.trim().isNotEmpty;
    return Align(
      alignment: Alignment.centerRight,
      child: Tooltip(
        message: 'Remember this',
        triggerMode: TooltipTriggerMode.longPress,
        child: GestureDetector(
          onLongPress:
              hasText
                  ? () => onRemember(normalizeRememberPrefill(message.text))
                  : null,
          onDoubleTap:
              hasText
                  ? () => onRemember(normalizeRememberPrefill(message.text))
                  : null,
          onSecondaryTapUp:
              hasText
                  ? (_) => onRemember(normalizeRememberPrefill(message.text))
                  : null,
          child: Container(
            margin: const EdgeInsets.only(
              bottom: AppSpacing.md,
              left: AppSpacing.xxl,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasImages)
                  Padding(
                    padding: EdgeInsets.only(
                      bottom: hasText ? AppSpacing.sm : 0,
                    ),
                    child: Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xs,
                      alignment: WrapAlignment.end,
                      children: [
                        for (final url in message.imageThumbs)
                          ClipRRect(
                            borderRadius: BorderRadius.circular(
                              AppSpacing.radius,
                            ),
                            child: Image.memory(
                              base64Decode(url.split(',').last),
                              width: 140,
                              height: 140,
                              fit: BoxFit.cover,
                            ),
                          ),
                      ],
                    ),
                  ),
                if (hasText)
                  Text(
                    message.text,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onPrimary,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _assistantBubble(BuildContext context) {
    final hasText = message.text.trim().isNotEmpty;
    final hasDiffusion =
        message.isDenoising &&
        message.diffusionContent != null &&
        message.diffusionContent!.trim().isNotEmpty;
    final streamingEmpty = message.isStreaming && !hasText && !hasDiffusion;

    return Align(
      alignment: Alignment.centerLeft,
      child: Tooltip(
        message: 'Remember this',
        triggerMode: TooltipTriggerMode.longPress,
        child: GestureDetector(
          onLongPress:
              hasText
                  ? () => onRemember(normalizeRememberPrefill(message.text))
                  : null,
          onDoubleTap:
              hasText
                  ? () => onRemember(normalizeRememberPrefill(message.text))
                  : null,
          onSecondaryTapUp:
              hasText
                  ? (_) => onRemember(normalizeRememberPrefill(message.text))
                  : null,
          child: Container(
            margin: const EdgeInsets.only(
              bottom: AppSpacing.lg,
              right: AppSpacing.xl,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Only when the model actually read something; plain replies look like chat.
                if (message.isResearch && (message.researchSteps.isNotEmpty || message.researchCheck != null))
                  ResearchCard(message: message),
                if (showThinking && message.thinking.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                    child: ThinkingPanel(
                      thinking: message.thinking,
                      initiallyExpanded: streamingEmpty,
                    ),
                  ),
                if (message.isDenoising &&
                    message.diffusionStep != null &&
                    message.diffusionTotal != null)
                  _DenoisingProgress(
                    step: message.diffusionStep!,
                    total: message.diffusionTotal!,
                  ),
                if (streamingEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
                    child: LoadingDots(),
                  )
                else if (hasDiffusion)
                  _diffusionBody(context)
                else if (hasText)
                  _markdown(context),
                if (message.sources.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _sourceChips(context),
                ],
                if (!message.isStreaming && hasText) _actions(context),
                if (message.followups.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _followups(context),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _diffusionBody(BuildContext context) {
    final theme = Theme.of(context);
    final raw = message.diffusionContent ?? '';
    final cleaned = raw.replaceAll(RegExp(r'<(?:eos|pad|unk)>'), '');

    return Opacity(
      opacity: 0.7,
      child: Text(
        cleaned,
        style: theme.textTheme.bodyMedium?.copyWith(
          height: 1.45,
          fontStyle: FontStyle.italic,
        ),
      ),
    );
  }

  String _enrichTextWithSourceLinks(String text, List<Source> sources) {
    var processed = text;
    final unique = <String, Source>{};
    for (final s in sources) {
      final t = s.title.toLowerCase();
      if (t.length >= 4) {
        unique[t] = s;
      }
    }

    final sortedTitles =
        unique.keys.toList()..sort((a, b) => b.length.compareTo(a.length));

    for (final title in sortedTitles) {
      final source = unique[title]!;
      final escTitle = RegExp.escape(title).replaceAll(RegExp(r' +'), r'\s+');
      final pattern = RegExp('\\b$escTitle(?:s)?\\b', caseSensitive: false);

      processed = processed.replaceAllMapped(pattern, (match) {
        final matchedText = match.group(0)!;
        final index = match.start;
        if (index > 0 && processed[index - 1] == '[') {
          return matchedText;
        }
        final afterIndex = match.end;
        if (afterIndex < processed.length &&
            processed.substring(afterIndex).startsWith('](')) {
          return matchedText;
        }
        final docKey = Uri.encodeComponent(source.documentKey);
        return '[$matchedText](source://$docKey)';
      });
    }
    return processed;
  }

  Widget _markdown(BuildContext context) {
    final theme = Theme.of(context);
    if (message.isError) {
      return NoticeCard(
        icon: Icons.error_outline,
        tone: AppTone.danger,
        child: Text(message.text),
      );
    }
    final enrichedData = _enrichTextWithSourceLinks(
      message.text,
      message.sources,
    );
    return MarkdownBody(
      data: enrichedData,
      selectable: true,
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        p: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
        a: TextStyle(
          color: theme.colorScheme.primary,
          decoration: TextDecoration.underline,
        ),
      ),
      onTapLink: (text, href, title) {
        if (href != null && href.startsWith('source://')) {
          final docKey = Uri.decodeComponent(
            href.replaceFirst('source://', ''),
          );
          final seen = <String>{};
          final unique = <Source>[];
          for (final s in message.sources) {
            if (seen.add(s.documentKey)) unique.add(s);
          }
          final source = unique.firstWhere(
            (s) => s.documentKey == docKey,
            orElse: () => unique.first,
          );
          onSourceTap(source, unique);
        } else if (href != null && href.isNotEmpty) {
          onLinkTap(href);
        }
      },
    );
  }

  Widget _sourceChips(BuildContext context) {
    final seen = <String>{};
    final unique = <Source>[];
    for (final s in message.sources) {
      if (seen.add(s.documentKey)) unique.add(s);
    }
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: [
        for (final s in unique)
          SourceChip(source: s, onTap: () => onSourceTap(s, unique)),
      ],
    );
  }

  Widget _actions(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.textTheme.bodySmall?.color;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            color: color,
            tooltip: 'Copy',
            icon: const Icon(Icons.copy_outlined),
            onPressed: onCopy,
          ),
          if (ttsEnabled)
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              color: isSpeaking ? theme.colorScheme.primary : color,
              tooltip: isSpeaking ? 'Stop' : 'Read aloud',
              icon: Icon(isSpeaking ? Icons.stop : Icons.volume_up_outlined),
              onPressed: onSpeak,
            ),
          if (showRetry)
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              color: color,
              tooltip: 'Try again',
              icon: const Icon(Icons.refresh),
              onPressed: onRetry,
            ),
        ],
      ),
    );
  }

  Widget _followups(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader('Keep exploring'),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final q in message.followups.take(3))
              FollowupChip(text: q, onTap: () => onFollowup(q)),
          ],
        ),
      ],
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Source detail bottom sheet
// ════════════════════════════════════════════════════════════════════════════

class _SourceDetailSheet extends ConsumerStatefulWidget {
  final Source initialSource;
  final List<Source> allSources;
  final String baseUrl;
  final SavedPassagesNotifier savedNotifier;
  final VoidCallback? onClose;
  const _SourceDetailSheet({
    super.key,
    this.onClose,
    required this.initialSource,
    required this.allSources,
    required this.baseUrl,
    required this.savedNotifier,
  });

  @override
  ConsumerState<_SourceDetailSheet> createState() => _SourceDetailSheetState();
}

class _SourceDetailSheetState extends ConsumerState<_SourceDetailSheet> {
  late PageController _pageController;
  late int _currentPage;
  final Map<int, bool> _savedMap = {};

  @override
  void initState() {
    super.initState();
    final idx = widget.allSources.indexWhere(
      (s) => s.documentKey == widget.initialSource.documentKey,
    );
    _currentPage = idx >= 0 ? idx : 0;
    _pageController = PageController(initialPage: _currentPage);
    for (var i = 0; i < widget.allSources.length; i++) {
      _savedMap[i] = widget.savedNotifier.isSaved(widget.allSources[i]);
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _toggleSave(int index) async {
    final s = widget.allSources[index];
    final isSaved = _savedMap[index] ?? false;
    if (isSaved) {
      await widget.savedNotifier.remove(s);
    } else {
      await widget.savedNotifier.save(s);
    }
    if (mounted) {
      setState(() {
        _savedMap[index] = !isSaved;
      });
    }
  }

  Future<void> _open(Source s) async {
    if (s.docId != null) {
      final libraryRepo = ref.read(libraryRepositoryProvider);
      final installed = await libraryRepo.isPackInstalled;
      if (installed && mounted) {
        final navigator = Navigator.of(context);
        if (widget.onClose != null) {
          widget.onClose!();
        } else {
          navigator.pop();
        }
        navigator.push(
          MaterialPageRoute(
            builder:
                (context) => OfflineReaderScreen(
                  docId: s.docId!,
                  title: s.title,
                  highlightBlockIds: s.blockIds,
                ),
          ),
        );
        return;
      }
    }

    final url = s.renderUrl(widget.baseUrl, highlight: s.excerpt);
    final uri = Uri.tryParse(url);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = widget.allSources.length;

    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            icon: AppIcons.source,
            title: total > 1 ? 'Source ${_currentPage + 1} of $total' : 'Source',
            onClose: widget.onClose,
            actions: [
              if (total > 1) ...[
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  tooltip: 'Previous source',
                  onPressed:
                      _currentPage > 0
                          ? () => _pageController.previousPage(
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeInOut,
                          )
                          : null,
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  tooltip: 'Next source',
                  onPressed:
                      _currentPage < total - 1
                          ? () => _pageController.nextPage(
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeInOut,
                          )
                          : null,
                ),
              ],
            ],
            bottom:
                total > 1
                    ? Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: List.generate(total, (index) {
                          final isCurrent = index == _currentPage;
                          return AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            margin: const EdgeInsets.symmetric(horizontal: 4),
                            width: isCurrent ? 12 : 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color:
                                  isCurrent
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.outlineVariant,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          );
                        }),
                      ),
                    )
                    : null,
          ),
          Flexible(
            // PageView needs a bounded height; the sheet caps it on short
            // screens.
            child: SizedBox(
              height: 380,
              child: PageView.builder(
                controller: _pageController,
                onPageChanged: (page) {
                  setState(() => _currentPage = page);
                },
                itemCount: total,
                itemBuilder: (context, index) {
                  final s = widget.allSources[index];
                  final isSaved = _savedMap[index] ?? false;
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.lg,
                    ),
                    child: ListView(
                      children: [
                        Text(
                          s.title,
                          style: theme.textTheme.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          // Research sources are cited passages, not ranked matches.
                          s.similarity > 0
                              ? 'Relevance ${(s.similarity * 100).round()}%'
                              : (s.page != null && '${s.page}' != 'None' ? 'Page ${s.page}' : 'Cited passage'),
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          s.excerpt,
                          style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _toggleSave(index),
                                icon: Icon(
                                  isSaved
                                      ? Icons.bookmark
                                      : Icons.bookmark_outline,
                                ),
                                label: Text(isSaved ? 'Saved' : 'Save passage'),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: () => _open(s),
                                icon: const Icon(Icons.open_in_new),
                                label: const Text('Open'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
