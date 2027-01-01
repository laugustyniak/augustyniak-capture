import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../recordings/domain/media_opener.dart';
import '../../settings/domain/provider_profile.dart';
import '../data/audioplayers_call_audio_player.dart';
import '../domain/call_audio_player.dart';
import '../domain/call_chat.dart';
import '../domain/call_chat_repository.dart';
import '../domain/call_chat_service.dart';
import '../domain/call_session.dart';
import '../domain/calls_repository.dart';
import '../domain/web_search_service.dart';

/// State manager for the Calls module: session library, unified session
/// workspace, dedicated audio player, multi-turn chat, and strictly
/// approval-gated web search.
class CallsController extends ChangeNotifier {
  CallsController({
    CallsRepository? repository,
    CallChatRepository Function()? chatRepositoryResolver,
    CallChatService chatService = const DisabledCallChatService(),
    WebSearchService Function({ProviderProfile? selectedProfile, required String sessionName})?
    webSearchResolver,
    List<ProviderProfile> Function()? enrichmentProfilesResolver,
    ProviderProfile? Function()? activeEnrichmentProfileResolver,
    CallAudioPlayer? audioPlayer,
    MediaOpener mediaOpener = const NoopMediaOpener(),
    String Function()? idFactory,
    DateTime Function()? clock,
  }) : _repository = repository ?? const EmptyCallsRepository(),
       _chatRepositoryResolver = chatRepositoryResolver,
       _chatService = chatService,
       _webSearchResolver = webSearchResolver ?? _defaultWebSearch,
       _enrichmentProfilesResolver =
           enrichmentProfilesResolver ?? (() => const <ProviderProfile>[]),
       _activeEnrichmentProfileResolver =
           activeEnrichmentProfileResolver ?? (() => null),
       _player = audioPlayer ?? AudioplayersCallAudioPlayer(),
       _mediaOpener = mediaOpener,
       _idFactory = idFactory ?? (() => const Uuid().v4()),
       _clock = clock ?? (() => DateTime.now().toUtc()) {
    _positionSub = _player.onPositionChanged.listen((Duration pos) {
      if (_disposed) return;
      _position = pos;
      _notify();
    });
    _durationSub = _player.onDurationChanged.listen((Duration dur) {
      if (_disposed) return;
      _duration = dur;
      _notify();
    });
    _completeSub = _player.onPlayerComplete.listen((_) {
      if (_disposed) return;
      _isPlaying = false;
      _position = Duration.zero;
      _loadedFilePath = null;
      _notify();
    });
  }

  final MemoryCallChatRepository _fallbackChatRepo =
      MemoryCallChatRepository();

  CallChatRepository get _chatRepo =>
      _chatRepositoryResolver?.call() ?? _fallbackChatRepo;

  static WebSearchService _defaultWebSearch({
    ProviderProfile? selectedProfile,
    required String sessionName,
  }) => const DisabledWebSearchService();

  static const List<double> playbackSpeeds = <double>[1.0, 1.25, 1.5, 2.0];

  final CallsRepository _repository;
  final CallChatRepository Function()? _chatRepositoryResolver;
  final CallChatService _chatService;
  final WebSearchService Function({
    ProviderProfile? selectedProfile,
    required String sessionName,
  })
  _webSearchResolver;
  final List<ProviderProfile> Function() _enrichmentProfilesResolver;
  final ProviderProfile? Function() _activeEnrichmentProfileResolver;
  final CallAudioPlayer _player;
  final MediaOpener _mediaOpener;
  final String Function() _idFactory;
  final DateTime Function() _clock;

  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<void>? _completeSub;
  bool _disposed = false;

  // Library state
  List<CallSessionSummary> _sessions = const <CallSessionSummary>[];
  bool _isLoading = false;
  bool _indexAvailable = true;
  String? _indexWarning;
  String? _error;
  String _searchQuery = '';
  CallSessionSourceKind? _sourceFilter;
  DateTime? _fromDate;
  DateTime? _toDate;

  // Selected session state
  String? _selectedSessionName;
  CallSessionDetail? _activeDetail;
  bool _isLoadingDetail = false;

  // Audio playback state
  int _activeTrackIndex = 0;
  bool _isPlaying = false;
  String? _loadedFilePath;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _playbackSpeed = 1.0;
  bool _followPlayback = true;
  String? _playbackError;

  // Chat & approval-gated web search state
  List<CallChatMessage> _messages = const <CallChatMessage>[];
  String? _selectedProfileId;
  bool _isSendingChat = false;
  String? _activeSearchMessageId;
  String? _chatError;

  // Getters — library
  List<CallSessionSummary> get sessions => _sessions;
  bool get isLoading => _isLoading;
  bool get indexAvailable => _indexAvailable;
  String? get indexWarning => _indexWarning;
  String? get error => _error;
  String get searchQuery => _searchQuery;
  CallSessionSourceKind? get sourceFilter => _sourceFilter;
  DateTime? get fromDate => _fromDate;
  DateTime? get toDate => _toDate;

  // Getters — active session
  String? get selectedSessionName => _selectedSessionName;
  CallSessionDetail? get activeDetail => _activeDetail;
  bool get isLoadingDetail => _isLoadingDetail;

  // Getters — playback
  int get activeTrackIndex => _activeTrackIndex;
  bool get isPlaying => _isPlaying;
  Duration get position => _position;
  Duration get duration {
    if (_duration > Duration.zero) return _duration;
    final double? sec = _activeDetail?.summary.durationSeconds;
    if (sec != null && sec > 0) {
      return Duration(milliseconds: (sec * 1000).round());
    }
    return Duration.zero;
  }

  double get playbackSpeed => _playbackSpeed;
  bool get followPlayback => _followPlayback;
  String? get playbackError => _playbackError;

  CallAudioTrack? get activeTrack {
    final List<CallAudioTrack> tracks =
        _activeDetail?.audioTracks ?? const <CallAudioTrack>[];
    if (tracks.isEmpty) return null;
    final int safeIndex = _activeTrackIndex.clamp(0, tracks.length - 1);
    return tracks[safeIndex];
  }

  /// Index of the transcript segment currently covered by [position], or `-1`.
  int get activeSegmentIndex {
    final List<CallSegment> segments =
        _activeDetail?.segments ?? const <CallSegment>[];
    if (segments.isEmpty) return -1;
    final double seconds = _position.inMilliseconds / 1000.0;
    if (seconds <= 0 && !_isPlaying) return -1;
    int candidate = -1;
    for (int i = 0; i < segments.length; i++) {
      final CallSegment seg = segments[i];
      if (seg.startSeconds <= seconds) {
        candidate = i;
      } else {
        break;
      }
    }
    if (candidate < 0) return -1;
    final CallSegment match = segments[candidate];
    final double? end = match.endSeconds;
    if (end != null && end > match.startSeconds && seconds >= end) {
      return -1;
    }
    return candidate;
  }

  // Getters — chat
  List<CallChatMessage> get messages => _messages;
  bool get isSendingChat => _isSendingChat;
  String? get activeSearchMessageId => _activeSearchMessageId;
  String? get chatError => _chatError;

  List<ProviderProfile> get enrichmentProfiles => _enrichmentProfilesResolver();

  ProviderProfile? get selectedProfile {
    final List<ProviderProfile> available = enrichmentProfiles;
    if (available.isEmpty) return null;
    final String? chosenId = _selectedProfileId;
    if (chosenId != null) {
      for (final ProviderProfile profile in available) {
        if (profile.id == chosenId) return profile;
      }
    }
    final ProviderProfile? active = _activeEnrichmentProfileResolver();
    if (active != null) {
      for (final ProviderProfile profile in available) {
        if (profile.id == active.id) return profile;
      }
    }
    return available.first;
  }

  bool get isWebSearchAvailable {
    final String name = _selectedSessionName ?? 'web-search';
    return _webSearchResolver(
      selectedProfile: selectedProfile,
      sessionName: name,
    ).isAvailable;
  }

  String? get webSearchUnavailableReason {
    final String name = _selectedSessionName ?? 'web-search';
    return _webSearchResolver(
      selectedProfile: selectedProfile,
      sessionName: name,
    ).unavailableReason;
  }

  // --- Library operations ---

  Future<void> refresh() async {
    _isLoading = true;
    _error = null;
    _notify();
    try {
      final CallsLibrarySnapshot snapshot = await _repository.listSessions(
        query: _searchQuery,
        fromDate: _fromDate,
        toDate: _toDate,
        kindFilter: _sourceFilter,
      );
      if (_disposed) return;
      _sessions = snapshot.sessions;
      _indexAvailable = snapshot.indexAvailable;
      _indexWarning = snapshot.indexWarning;
    } catch (error) {
      if (_disposed) return;
      _error = 'Failed to load calls library: $error';
    } finally {
      if (!_disposed) {
        _isLoading = false;
        _notify();
      }
    }
  }

  Future<void> setSearchQuery(String query) async {
    if (query == _searchQuery) return;
    _searchQuery = query;
    await refresh();
  }

  Future<void> setSourceFilter(CallSessionSourceKind? kind) async {
    if (kind == _sourceFilter) return;
    _sourceFilter = kind;
    await refresh();
  }

  Future<void> setDateRange({DateTime? fromDate, DateTime? toDate}) async {
    _fromDate = fromDate;
    _toDate = toDate;
    await refresh();
  }

  Future<void> selectSession(String name, {double? initialSeekSeconds}) async {
    if (_selectedSessionName != name) {
      await stopPlayback();
      _selectedSessionName = name;
      _activeDetail = null;
      _activeTrackIndex = 0;
      _playbackError = null;
      _chatError = null;
      _messages = const <CallChatMessage>[];
    }
    _isLoadingDetail = true;
    _notify();

    try {
      final CallSessionDetail? detail = await _repository.loadSession(name);
      if (_disposed || _selectedSessionName != name) return;
      _activeDetail = detail;
      _activeTrackIndex = 0;
      _duration = detail?.summary.durationSeconds != null
          ? Duration(
              milliseconds: (detail!.summary.durationSeconds! * 1000).round(),
            )
          : Duration.zero;
      _loadMessagesFor(name);
      if (initialSeekSeconds != null && initialSeekSeconds > 0) {
        _position = Duration(
          milliseconds: (initialSeekSeconds * 1000).round(),
        );
      } else {
        _position = Duration.zero;
      }
    } catch (error) {
      if (_disposed || _selectedSessionName != name) return;
      _error = 'Failed to load session "$name": $error';
    } finally {
      if (!_disposed && _selectedSessionName == name) {
        _isLoadingDetail = false;
        _notify();
      }
    }
  }

  void reloadMessages() {
    final String? name = _selectedSessionName;
    if (name == null) return;
    _loadMessagesFor(name);
    _notify();
  }

  void _loadMessagesFor(String sessionName) {
    final List<CallChatMessage> legacy = _repository.loadLegacyAnalyses(
      sessionName,
    );
    final List<CallChatMessage> stored = _chatRepo.listMessages(
      sessionName,
    );
    _messages = <CallChatMessage>[...legacy, ...stored];
  }

  Future<String?> readMarkdownDocument(String relativePath) async {
    final String? folder = _activeDetail?.summary.folderPath;
    if (folder == null || folder.isEmpty) return null;
    return _repository.readMarkdownDocument(folder, relativePath);
  }

  // --- Audio playback ---

  Future<void> togglePlayback() async {
    final CallAudioTrack? track = activeTrack;
    if (track == null) {
      _playbackError = 'No audio file available for this session.';
      _notify();
      return;
    }
    _playbackError = null;
    try {
      if (_isPlaying) {
        await _player.pause();
        _isPlaying = false;
      } else if (_loadedFilePath == track.filePath) {
        await _player.resume();
        _isPlaying = true;
      } else {
        if (!File(track.filePath).existsSync()) {
          _playbackError = 'Audio file is missing: ${track.filePath}';
          _notify();
          return;
        }
        await _player.playFile(
          track.filePath,
          speed: _playbackSpeed,
          startAt: _position > Duration.zero ? _position : null,
        );
        _loadedFilePath = track.filePath;
        _isPlaying = true;
      }
    } catch (error) {
      _playbackError = 'Could not play audio: $error';
      _isPlaying = false;
    }
    _notify();
  }

  Future<void> stopPlayback() async {
    try {
      await _player.stop();
    } catch (_) {
      // Ignore teardown errors from platform player.
    }
    _isPlaying = false;
    _loadedFilePath = null;
    _position = Duration.zero;
    _notify();
  }

  Future<void> seekTo(Duration target) async {
    final Duration maxDur = duration;
    Duration bounded = target < Duration.zero ? Duration.zero : target;
    if (maxDur > Duration.zero && bounded > maxDur) {
      bounded = maxDur;
    }
    _position = bounded;
    _playbackError = null;
    if (_loadedFilePath != null) {
      try {
        await _player.seek(bounded);
      } catch (error) {
        _playbackError = 'Could not seek audio: $error';
      }
    }
    _notify();
  }

  Future<void> playFromSeconds(double seconds) async {
    final CallAudioTrack? track = activeTrack;
    if (track == null) {
      _playbackError = 'No audio file available for this session.';
      _notify();
      return;
    }
    final Duration target = Duration(
      milliseconds: (seconds < 0 ? 0 : seconds * 1000).round(),
    );
    _position = target;
    _playbackError = null;
    try {
      if (_loadedFilePath == track.filePath) {
        await _player.seek(target);
        if (!_isPlaying) {
          await _player.resume();
          _isPlaying = true;
        }
      } else {
        if (!File(track.filePath).existsSync()) {
          _playbackError = 'Audio file is missing: ${track.filePath}';
          _notify();
          return;
        }
        await _player.playFile(
          track.filePath,
          speed: _playbackSpeed,
          startAt: target,
        );
        _loadedFilePath = track.filePath;
        _isPlaying = true;
      }
    } catch (error) {
      _playbackError = 'Could not play from timestamp: $error';
      _isPlaying = false;
    }
    _notify();
  }

  Future<void> selectTrack(int index) async {
    final List<CallAudioTrack> tracks =
        _activeDetail?.audioTracks ?? const <CallAudioTrack>[];
    if (index < 0 || index >= tracks.length || index == _activeTrackIndex) {
      return;
    }
    final bool wasPlaying = _isPlaying;
    final Duration resumeAt = _position;
    await stopPlayback();
    _activeTrackIndex = index;
    _position = resumeAt;
    if (wasPlaying) {
      await togglePlayback();
    } else {
      _notify();
    }
  }

  Future<void> cycleSpeed() async {
    final int idx = playbackSpeeds.indexOf(_playbackSpeed);
    _playbackSpeed = playbackSpeeds[(idx + 1) % playbackSpeeds.length];
    if (_loadedFilePath != null) {
      try {
        await _player.setPlaybackRate(_playbackSpeed);
      } catch (_) {
        // Keep selected speed for next play.
      }
    }
    _notify();
  }

  void setFollowPlayback(bool value) {
    if (_followPlayback == value) return;
    _followPlayback = value;
    _notify();
  }

  Future<void> openExternalVideo() async {
    final String? videoPath = _activeDetail?.videoPath;
    if (videoPath == null || videoPath.isEmpty) return;
    try {
      await _mediaOpener.open(videoPath);
    } catch (error) {
      _playbackError = 'Could not open video externally: $error';
      _notify();
    }
  }

  // --- Chat & strictly approval-gated web search ---

  void selectProfile(String? profileId) {
    if (_selectedProfileId == profileId) return;
    _selectedProfileId = profileId;
    _notify();
  }

  Future<void> sendMessage(String rawText) async {
    final String text = rawText.trim();
    final CallSessionDetail? session = _activeDetail;
    final ProviderProfile? profile = selectedProfile;
    if (text.isEmpty || session == null || _isSendingChat) return;
    if (profile == null) {
      _chatError = 'Configure an enrichment profile in Models to use call chat.';
      _notify();
      return;
    }

    _chatError = null;
    _isSendingChat = true;
    final CallChatRepository chatRepo = _chatRepo;
    final List<CallChatMessage> priorHistory = List<CallChatMessage>.from(
      _messages,
    );

    final CallChatMessage userMsg = CallChatMessage(
      id: _idFactory(),
      sessionName: session.summary.name,
      role: CallChatRole.user,
      content: text,
      createdAt: _clock(),
    );
    chatRepo.saveMessage(userMsg);
    _loadMessagesFor(session.summary.name);
    _notify();

    try {
      final CallChatReply reply = await _chatService.reply(
        session: session,
        history: priorHistory,
        userMessage: text,
        profile: profile,
      );
      if (_disposed) return;

      final WebSearchProposal? proposal =
          (reply.proposedWebQuery ?? '').trim().isNotEmpty
          ? WebSearchProposal(
              query: reply.proposedWebQuery!.trim(),
              reason: reply.proposedWebReason,
              status: WebSearchProposalStatus.pending,
            )
          : null;

      final CallChatMessage assistantMsg = CallChatMessage(
        id: _idFactory(),
        sessionName: session.summary.name,
        role: CallChatRole.assistant,
        content: reply.answer,
        createdAt: _clock(),
        model: profile.model,
        profileName: profile.name,
        webSearch: proposal,
      );
      chatRepo.saveMessage(assistantMsg);
      _loadMessagesFor(session.summary.name);
    } catch (error) {
      if (_disposed) return;
      _chatError = 'Chat request failed: $error';
    } finally {
      if (!_disposed) {
        _isSendingChat = false;
        _notify();
      }
    }
  }

  /// Stages an explicit web search approval card without executing any request.
  void proposeManualWebSearch(String rawQuery, {String? reason}) {
    final String query = rawQuery.trim();
    final String? sessionName = _selectedSessionName;
    if (query.isEmpty || sessionName == null) return;

    final CallChatMessage msg = CallChatMessage(
      id: _idFactory(),
      sessionName: sessionName,
      role: CallChatRole.webSearch,
      content: 'Proposed web search for approval.',
      createdAt: _clock(),
      webSearch: WebSearchProposal(
        query: query,
        reason: reason ?? 'Requested manually',
        status: WebSearchProposalStatus.pending,
      ),
    );
    _chatRepo.saveMessage(msg);
    _loadMessagesFor(sessionName);
    _chatError = null;
    _notify();
  }

  /// Executes a web search **only after explicit user approval** of the
  /// concrete [editedQuery] (or the proposal's stored query).
  Future<void> approveWebSearch(
    String messageId, {
    String? editedQuery,
  }) async {
    final CallSessionDetail? session = _activeDetail;
    if (session == null || _activeSearchMessageId != null) return;
    final CallChatMessage? target = _messages
        .where((CallChatMessage m) => m.id == messageId && !m.isLegacyAnalysis)
        .firstOrNull;
    final WebSearchProposal? proposal = target?.webSearch;
    if (target == null || proposal == null) return;

    final String approvedQuery = (editedQuery ?? proposal.query).trim();
    if (approvedQuery.isEmpty) {
      _chatError = 'Enter a non-empty search query before approving.';
      _notify();
      return;
    }

    final ProviderProfile? profile = selectedProfile;
    final WebSearchService searchService = _webSearchResolver(
      selectedProfile: profile,
      sessionName: session.summary.name,
    );
    final CallChatRepository chatRepo = _chatRepo;

    if (!searchService.isAvailable) {
      final CallChatMessage failed = target.copyWith(
        webSearch: proposal.copyWith(
          query: approvedQuery,
          status: WebSearchProposalStatus.failed,
          error:
              searchService.unavailableReason ??
              'Web search is not configured.',
        ),
      );
      chatRepo.updateMessage(failed);
      _loadMessagesFor(session.summary.name);
      _notify();
      return;
    }

    _activeSearchMessageId = messageId;
    _chatError = null;
    _notify();

    try {
      final List<WebSearchResultItem> results = await searchService.search(
        approvedQuery,
      );
      if (_disposed) return;

      final CallChatMessage approvedMsg = target.copyWith(
        webSearch: proposal.copyWith(
          query: approvedQuery,
          status: WebSearchProposalStatus.approved,
          results: results,
          clearError: true,
        ),
      );
      chatRepo.updateMessage(approvedMsg);
      _loadMessagesFor(session.summary.name);
      _notify();

      // Synthesize a grounded answer from the approved search results if a
      // chat profile is available.
      if (profile != null) {
        _isSendingChat = true;
        _notify();
        final CallChatReply followUp = await _chatService.reply(
          session: session,
          history: _messages,
          userMessage:
              'Using the approved web search results for "$approvedQuery", '
              'answer the pending question concisely and cite relevant URLs.',
          profile: profile,
          approvedWebResults: results,
          approvedWebQuery: approvedQuery,
        );
        if (_disposed) return;
        final CallChatMessage answerMsg = CallChatMessage(
          id: _idFactory(),
          sessionName: session.summary.name,
          role: CallChatRole.assistant,
          content: followUp.answer,
          createdAt: _clock(),
          model: profile.model,
          profileName: profile.name,
        );
        chatRepo.saveMessage(answerMsg);
        _loadMessagesFor(session.summary.name);
      }
    } catch (error) {
      if (_disposed) return;
      final CallChatMessage failed = target.copyWith(
        webSearch: proposal.copyWith(
          query: approvedQuery,
          status: WebSearchProposalStatus.failed,
          error: 'Web search failed: $error',
        ),
      );
      chatRepo.updateMessage(failed);
      _loadMessagesFor(session.summary.name);
    } finally {
      if (!_disposed) {
        _activeSearchMessageId = null;
        _isSendingChat = false;
        _notify();
      }
    }
  }

  void dismissWebSearch(String messageId) {
    final String? sessionName = _selectedSessionName;
    if (sessionName == null) return;
    final CallChatMessage? target = _messages
        .where((CallChatMessage m) => m.id == messageId && !m.isLegacyAnalysis)
        .firstOrNull;
    final WebSearchProposal? proposal = target?.webSearch;
    if (target == null || proposal == null) return;
    final CallChatMessage dismissed = target.copyWith(
      webSearch: proposal.copyWith(
        status: WebSearchProposalStatus.dismissed,
        clearError: true,
      ),
    );
    _chatRepo.updateMessage(dismissed);
    _loadMessagesFor(sessionName);
    _notify();
  }

  void clearChatHistory() {
    final String? sessionName = _selectedSessionName;
    if (sessionName == null) return;
    _chatRepo.clearSession(sessionName);
    _loadMessagesFor(sessionName);
    _chatError = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_positionSub?.cancel());
    unawaited(_durationSub?.cancel());
    unawaited(_completeSub?.cancel());
    unawaited(_player.dispose());
    super.dispose();
  }
}
