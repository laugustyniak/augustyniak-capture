import '../../../core/http/transport_guard.dart';
import '../../costs/domain/usage_sink.dart';
import '../../enrichment/data/http_chat_enrichment_service.dart';
import '../../enrichment/data/http_embedding_service.dart';
import '../../enrichment/domain/embedding_service.dart';
import '../../enrichment/domain/enrichment_service.dart';
import '../../processing/data/http_vision_ocr_service.dart';
import '../../processing/data/ocr_service.dart';
import '../../transcription/data/transcription_service.dart';
import 'token_cipher.dart';

/// What a profile is *for*.
///
/// One list holds both kinds because everything else about them — name,
/// endpoint, model, token, editor UI — is identical; only the request body
/// differs, and that difference lives entirely in the two `to…Service()`
/// methods below.
enum ProfileKind {
  transcription,
  enrichment,

  /// A speech model running on this machine rather than an endpoint.
  ///
  /// It is a profile kind rather than a separate setting because the Models tab
  /// already manages named things with an active selection per kind, and a
  /// local model is asked the same questions: what is it called, which one is
  /// active, and what language should it assume. A separate local-engine
  /// setting beside the profile list would make two sources of truth about
  /// which transcriber is active, and the bug that follows is a user who
  /// switched one and is still being charged by the other.
  ///
  /// **An older build reads this as [transcription]** — [fromName] falls back
  /// rather than dropping, which is right for every row written before kinds
  /// existed and wrong here. Such a build then posts to a blank endpoint and
  /// degrades to the disabled service: a local profile in an old build is
  /// inert, not destructive. Written down before it is discovered.
  localWhisper,

  /// The TinyASR engine on this machine, beside [localWhisper]: same seam,
  /// same model store, a different library and model files.
  ///
  /// **An older build reads this as [transcription]** and, the endpoint being
  /// blank, degrades to the disabled service: inert, not destructive.
  localTinyAsr,

  /// A streaming (WebSocket) speech endpoint used while recording, so the
  /// transcript grows on screen as the user speaks.
  ///
  /// Last in the enum on purpose: stored names never shift. **An older build
  /// reads this as [transcription]** ([fromName] falls back), gets a null
  /// request endpoint because its guard refuses `wss`, and degrades to the
  /// disabled service: a live profile in an old build is inert, not
  /// destructive.
  liveTranscription;

  /// Legacy rows have no `kind`, and every profile written before enrichment
  /// existed was a transcription profile.
  static ProfileKind fromName(String? name) =>
      ProfileKind.values.asNameMap()[name] ?? ProfileKind.transcription;

  /// Section header in the Models tab.
  String get label => switch (this) {
    ProfileKind.transcription => 'TRANSCRIPTION PROFILES',
    ProfileKind.enrichment => 'ENRICHMENT PROFILES',
    ProfileKind.localWhisper ||
    ProfileKind.localTinyAsr => 'ON-DEVICE MODELS',
    ProfileKind.liveTranscription => 'LIVE DICTATION PROFILES',
  };

  /// Whether this kind reaches the network at all. Read by the editor, which
  /// has no endpoint or token to ask for on a local profile.
  bool get isRemote =>
      this != ProfileKind.localWhisper && this != ProfileKind.localTinyAsr;
}

/// A named transcription endpoint the user can switch between.
///
/// One profile is active at a time; `SettingsController` turns it into the
/// `TranscriptionService` that `RecordingsController` uses for the next job.
class ProviderProfile {
  const ProviderProfile({
    required this.id,
    required this.name,
    required this.endpoint,
    this.kind = ProfileKind.transcription,
    this.model,
    this.language,
    this.bearerToken,
  });

  final String id;
  final String name;

  /// Which pipeline stage this profile configures. Defaults to
  /// [ProfileKind.transcription] so every row written before enrichment existed
  /// keeps its meaning.
  final ProfileKind kind;

  /// Full transcription URL, e.g. `https://api.openai.com/v1/audio/transcriptions`.
  final String endpoint;

  /// Model form field. Required by OpenAI, ignored by servers that don't read it.
  final String? model;

  /// Optional ISO-639-1 hint (`pl`, `en`). Skips language auto-detection.
  final String? language;

  /// Encrypted at rest when the OS keyring is available (see `TokenCipher`).
  /// A new value is refused when secure credential storage is unavailable.
  /// In memory this is normally the plaintext value, but after a failed
  /// decrypt (keyring wiped or locked) it holds the sealed `enc:v1:` blob so
  /// the stored token is never destroyed — [usableBearerToken] filters that
  /// case out for request headers.
  final String? bearerToken;

  bool get hasEndpoint => endpoint.trim().isNotEmpty;

  /// Whether this profile would put the bearer token, the audio and the
  /// transcript on the wire in the clear.
  ///
  /// **Refused unless HTTPS, or HTTP to a host that is the user's own.**
  /// `http://localhost:11434` (Ollama) and
  /// `http://localhost:8080` (llama.cpp) are first-class setups this app ships
  /// presets for, and a model server on the desk under the LAN is the same
  /// decision — flagging those would train the warning away, which costs more
  /// than it buys. Plain HTTP to a host on the internet and unsupported
  /// network schemes are blocked: the endpoint is free text behind a
  /// `hasScheme` guard, so it takes one copied example.
  ///
  /// An endpoint that reaches nothing at all is not flagged: it already
  /// degrades to the disabled service, and a second complaint about the same
  /// field would bury the first.
  bool get usesInsecureTransport {
    final Uri? uri = hasEndpoint ? Uri.tryParse(endpoint.trim()) : null;
    return uri != null && uri.hasScheme && !_endpointIsAllowed(uri);
  }

  /// The token a request may actually send: null when unset, blank, or still
  /// sealed because decryption failed. A sealed blob must never leak into an
  /// `Authorization` header.
  String? get usableBearerToken {
    final String? token = _blankToNull(bearerToken);
    if (token == null || TokenCipher.isSealed(token)) return null;
    return token;
  }

  /// Host shown in list rows so the user can tell profiles apart at a glance.
  String get host {
    final Uri? parsed = Uri.tryParse(endpoint);
    if (parsed == null || parsed.host.isEmpty) return endpoint;
    return parsed.host;
  }

  /// Whether this profile is known to support vision OCR (multimodal image inputs)
  /// when used as an enrichment profile.
  ///
  /// OCR rides on the enrichment profile, but some providers (like Groq's
  /// production chat models) or text-only models do not accept image payloads.
  /// Remote transcription profiles and local Whisper models return false.
  /// Custom enrichment endpoints default to true unless configured with an
  /// explicitly known text-only model or host.
  bool get supportsVision {
    if (kind != ProfileKind.enrichment) return false;
    final String hostName = host.toLowerCase();
    final String endpointLower = endpoint.toLowerCase();
    if (hostName.contains('groq.com') || endpointLower.contains('groq.com')) {
      return false;
    }
    if (model == null || model!.trim().isEmpty) {
      return true;
    }
    final String m = model!.trim().toLowerCase();
    if (m.contains('vision') ||
        m.contains('vl') ||
        m.contains('llava') ||
        m.contains('4o') ||
        m.contains('5.') ||
        m.contains('gemini') ||
        m.contains('claude-3') ||
        m.contains('claude-4') ||
        m.contains('claude-sonnet') ||
        m.contains('claude-haiku') ||
        m.contains('claude-opus') ||
        m.contains('claude-fable') ||
        m.contains('gemma3')) {
      return true;
    }
    if (_isKnownTextOnlyModel(m)) {
      return false;
    }
    return true;
  }

  ProviderProfile copyWith({
    String? name,
    String? endpoint,
    ProfileKind? kind,
    String? model,
    String? language,
    String? bearerToken,
    bool clearModel = false,
    bool clearLanguage = false,
    bool clearBearerToken = false,
  }) {
    return ProviderProfile(
      id: id,
      name: name ?? this.name,
      endpoint: endpoint ?? this.endpoint,
      kind: kind ?? this.kind,
      model: clearModel ? null : (model ?? this.model),
      language: clearLanguage ? null : (language ?? this.language),
      bearerToken: clearBearerToken ? null : (bearerToken ?? this.bearerToken),
    );
  }

  /// Build the service for this profile. Returns the disabled service when the
  /// endpoint is blank or unparseable, so a half-filled profile degrades to the
  /// "not configured" error instead of throwing at capture time.
  ///
  /// **The kind is read before the endpoint, and that order is the change a
  /// local profile forced.** The blank-endpoint guard below is deliberate and
  /// documented — but a local profile has no endpoint by definition, and
  /// reading a missing URL as a broken profile would make every on-device
  /// model silently disabled. Local transcription is built by the settings
  /// controller, which owns the engine and the model store; this method only
  /// refuses to invent a remote service for it.
  TranscriptionService toService({
    UsageSink usageSink = const NoopUsageSink(),
  }) {
    // A live profile speaks WebSocket; the settings controller builds its
    // service. Never hand its endpoint to the HTTP client.
    if (!kind.isRemote || kind == ProfileKind.liveTranscription) {
      return const DisabledTranscriptionService();
    }
    final Uri? uri = _requestEndpoint;
    if (uri == null) {
      return const DisabledTranscriptionService();
    }
    return HttpWhisperTranscriptionService(
      endpoint: uri,
      bearerToken: usableBearerToken,
      model: _blankToNull(model),
      language: _blankToNull(language),
      usageSink: usageSink,
    );
  }

  /// Build the enrichment service for this profile. Same
  /// blank-or-schemeless guard as [toService]: a half-filled profile degrades
  /// to the disabled service rather than throwing mid-pipeline.
  ///
  /// No `language` — the chat request asks the model to answer in the language
  /// of the input, so a per-profile hint would only fight it.
  EnrichmentService toEnrichmentService({
    UsageSink usageSink = const NoopUsageSink(),
  }) {
    final Uri? uri = _requestEndpoint;
    if (uri == null) {
      return const DisabledEnrichmentService();
    }
    return HttpChatEnrichmentService(
      endpoint: uri,
      bearerToken: usableBearerToken,
      model: _blankToNull(model),
      usageSink: usageSink,
    );
  }

  /// Build the image-OCR service for this profile. OCR deliberately has no
  /// profile kind of its own: it rides the **enrichment** profile, because a
  /// vision-capable chat endpoint is exactly what enrichment already talks to,
  /// and one profile configuring both stages beats a third Models-tab section.
  /// Same blank-or-schemeless guard as [toService].
  OcrService toOcrService({UsageSink usageSink = const NoopUsageSink()}) {
    final Uri? uri = _requestEndpoint;
    if (uri == null) {
      return const DisabledOcrService();
    }
    return HttpVisionOcrService(
      endpoint: uri,
      bearerToken: usableBearerToken,
      model: _blankToNull(model),
      usageSink: usageSink,
    );
  }

  /// Build the embedding service for this profile (#272): the same server and
  /// token, the `/embeddings` path beside `/chat/completions`, and the model
  /// the user named for it — a chat model cannot embed. Disabled when the
  /// endpoint has no recognisable chat path, rather than guessing one.
  EmbeddingService toEmbeddingService({
    required String model,
    UsageSink usageSink = const NoopUsageSink(),
  }) {
    final Uri? uri = _requestEndpoint;
    final Uri? embeddings = uri == null ? null : embeddingsEndpointFor(uri);
    if (embeddings == null) return const DisabledEmbeddingService();
    return HttpEmbeddingService(
      endpoint: embeddings,
      model: model,
      bearerToken: usableBearerToken,
      usageSink: usageSink,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'endpoint': endpoint,
    'kind': kind.name,
    'model': model,
    'language': language,
    'bearerToken': bearerToken,
  };

  factory ProviderProfile.fromJson(Map<String, dynamic> json) {
    return ProviderProfile(
      id: json['id'] as String,
      name: json['name'] as String? ?? 'Profile',
      endpoint: json['endpoint'] as String? ?? '',
      kind: ProfileKind.fromName(json['kind'] as String?),
      model: json['model'] as String?,
      language: json['language'] as String?,
      bearerToken: json['bearerToken'] as String?,
    );
  }

  static String? _blankToNull(String? value) {
    if (value == null) return null;
    final String trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// A remote endpoint that is complete enough and safe enough to request.
  /// Loopback and private-network HTTP remain valid for user-owned model
  /// servers; public hosts require HTTPS.
  Uri? get _requestEndpoint {
    final Uri? uri = hasEndpoint ? Uri.tryParse(endpoint.trim()) : null;
    if (uri == null || !uri.hasScheme || !_endpointIsAllowed(uri)) {
      return null;
    }
    return uri;
  }

  bool _endpointIsAllowed(Uri uri) => kind == ProfileKind.liveTranscription
      ? liveEndpointIsAllowed(uri)
      : providerEndpointIsAllowed(uri);

  static const Set<String> _knownTextOnlyModels = <String>{
    'gpt-3.5-turbo',
    'gpt-3.5',
    'text-davinci-003',
    'text-davinci-002',
    'text-curie-001',
    'text-babbage-001',
    'text-ada-001',
    'llama-3.3-70b-versatile',
    'llama-3.1-70b-versatile',
    'llama-3.1-8b-instant',
    'llama-3.2-1b',
    'llama-3.2-3b',
    'openai/gpt-oss-120b',
    'openai/gpt-oss-20b',
    'mixtral-8x7b-32768',
    'gemma2-9b-it',
    'deepseek-r1',
    'deepseek-v3',
    'claude-2',
    'claude-2.0',
    'claude-2.1',
    'claude-instant-1.2',
  };

  static bool _isKnownTextOnlyModel(String modelName) {
    final String normalized = modelName.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    if (_knownTextOnlyModels.contains(normalized)) return true;

    final String baseName = normalized.split(':').first;
    if (_knownTextOnlyModels.contains(baseName)) return true;

    if (baseName == 'llama3' ||
        baseName == 'llama3.1' ||
        baseName == 'llama3.3' ||
        baseName == 'llama2' ||
        baseName == 'mistral' ||
        baseName == 'phi' ||
        baseName == 'phi3' ||
        baseName == 'phi4' ||
        baseName == 'gemma' ||
        baseName == 'gemma2' ||
        baseName == 'qwen2' ||
        baseName == 'qwen2.5' ||
        baseName == 'deepseek-coder' ||
        baseName == 'deepseek-r1' ||
        baseName == 'deepseek-v3') {
      return true;
    }
    return false;
  }
}

/// Starting points offered by the "add profile" sheet in the Models tab.
class ProviderPreset {
  const ProviderPreset({
    required this.name,
    required this.endpoint,
    this.kind = ProfileKind.transcription,
    this.model,
    this.models = const <String>[],
    this.tokenHint,
    this.language,
  });

  final String name;
  final String endpoint;

  /// Which section of the Models tab offers this preset.
  final ProfileKind kind;

  /// The model pre-filled when the preset is picked.
  final String? model;

  /// Known-good models for this provider, offered as suggestion chips in the
  /// editor. A static list, not a `/models` fetch: it degrades to nothing when
  /// stale, and the field stays free-text either way.
  final List<String> models;

  /// Shown under the token field so the user knows what kind of key to paste.
  final String? tokenHint;

  /// The language hint pre-filled when the preset is picked. Null leaves the
  /// field as it was.
  final String? language;

  static const List<ProviderPreset> all = <ProviderPreset>[
    // OpenAI's current recommendation for transcribing recorded speech.
    // `gpt-4o-transcribe` and its mini variant still work but are the previous
    // generation; whisper-1 keeps its own preset below for the one property it
    // has and none of the LLM-based models do — see the note there.
    ProviderPreset(
      name: 'OpenAI transcribe',
      endpoint: 'https://api.openai.com/v1/audio/transcriptions',
      model: 'gpt-transcribe',
      models: <String>[
        'gpt-transcribe',
        'gpt-4o-transcribe',
        'gpt-4o-mini-transcribe',
        'whisper-1',
      ],
      tokenHint: 'OpenAI API key (sk-…)',
    ),
    // Kept as its own preset, and not because it is older: whisper-1 is the
    // only hosted model here with **no output-token ceiling**. This still
    // matters for an unsplit request and on any platform without a splitter;
    // `TranscriptionLimits` caps the LLM-based models at ~8 min and whisper-1
    // only at 25 MB.
    ProviderPreset(
      name: 'OpenAI Whisper',
      endpoint: 'https://api.openai.com/v1/audio/transcriptions',
      model: 'whisper-1',
      models: <String>['whisper-1', 'gpt-transcribe'],
      tokenHint: 'OpenAI API key (sk-…)',
    ),
    ProviderPreset(
      name: 'Groq',
      endpoint: 'https://api.groq.com/openai/v1/audio/transcriptions',
      model: 'whisper-large-v3-turbo',
      models: <String>['whisper-large-v3-turbo', 'whisper-large-v3'],
      tokenHint: 'Groq API key (gsk_…)',
    ),
    ProviderPreset(
      name: 'Local whisper.cpp',
      endpoint: 'http://localhost:8080/inference',
    ),
    ProviderPreset(name: 'Custom endpoint', endpoint: ''),
    // Enrichment presets double as OCR providers: the active enrichment
    // profile also powers image OCR, so every model listed here should be
    // vision-capable (or the provider ignores images gracefully).
    // The default is the cheapest of the current family rather than the most
    // capable one: this stage writes a title, a category, four tags and a
    // summary from at most 12 000 characters, and it runs on every capture.
    // The frontier models are listed for anyone who wants them.
    ProviderPreset(
      name: 'OpenAI',
      kind: ProfileKind.enrichment,
      endpoint: 'https://api.openai.com/v1/chat/completions',
      model: 'gpt-5.6-luna',
      models: <String>[
        'gpt-5.6-luna',
        'gpt-5.6-terra',
        'gpt-5.6-sol',
        'gpt-4o-mini',
      ],
      tokenHint: 'OpenAI API key (sk-…)',
    ),
    ProviderPreset(
      name: 'Anthropic',
      kind: ProfileKind.enrichment,
      // Anthropic's OpenAI-compatible endpoint — same request shape as the
      // rest, so no dedicated adapter is needed. Two caveats that only bite
      // here: the compatibility layer **ignores `response_format`**, so the
      // JSON contract rests entirely on the prompt (which is why
      // `_stripFence` and the field-by-field degrade in the parser matter more
      // for this provider than for OpenAI); and `image_url` data URLs *are*
      // supported, so the OCR path this profile also powers works.
      endpoint: 'https://api.anthropic.com/v1/chat/completions',
      model: 'claude-haiku-4-5',
      models: <String>[
        'claude-haiku-4-5',
        'claude-sonnet-5',
        'claude-opus-5',
        'claude-fable-5',
      ],
      tokenHint: 'Anthropic API key (sk-ant-…)',
    ),
    ProviderPreset(
      name: 'Google Gemini',
      kind: ProfileKind.enrichment,
      // Gemini's OpenAI-compatibility layer, so no dedicated adapter is needed
      // here either. Same caveat as Anthropic and for the same reason: Google
      // documents structured output through its own schema parameter and does
      // **not** promise `response_format: json_object` on this layer, so the
      // JSON contract rests on the prompt — which is what `_stripFence` and the
      // field-by-field degrade in the parser are for. `image_url` data URLs are
      // supported, so the OCR path this profile also powers works.
      endpoint:
          'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
      model: 'gemini-3.6-flash',
      models: <String>[
        'gemini-3.6-flash',
        'gemini-3.5-flash-lite',
        'gemini-3.1-pro',
      ],
      tokenHint: 'Google AI Studio API key (AIza…)',
    ),
    // Groq's production line-up has no vision model, so this profile enriches
    // text well and cannot do OCR — an image capture on it lands `failed`,
    // retryable, with the source intact. Pick OpenAI, Anthropic or Gemini (or a
    // local vision model) if you capture images.
    ProviderPreset(
      name: 'Groq chat',
      kind: ProfileKind.enrichment,
      endpoint: 'https://api.groq.com/openai/v1/chat/completions',
      model: 'llama-3.3-70b-versatile',
      models: <String>[
        'llama-3.3-70b-versatile',
        'openai/gpt-oss-120b',
        'openai/gpt-oss-20b',
      ],
      tokenHint: 'Groq API key (gsk_…) — note: does not support image OCR',
    ),
    ProviderPreset(
      name: 'Local Ollama',
      kind: ProfileKind.enrichment,
      endpoint: 'http://localhost:11434/v1/chat/completions',
      model: 'qwen2.5vl',
      models: <String>['qwen2.5vl', 'llama3.2-vision', 'gemma3', 'llava'],
    ),
    ProviderPreset(
      name: 'Custom endpoint',
      kind: ProfileKind.enrichment,
      endpoint: '',
    ),
    // Live dictation: streaming speech-to-text beside recording. The audio is
    // still saved first and transcribed in batch if the stream fails. Wire
    // details (and what is unverified) are in the adapters under
    // `transcription/data/live/`. The factory picks the adapter by host, so a
    // custom endpoint has no preset here.
    ProviderPreset(
      name: 'Deepgram Nova-3',
      kind: ProfileKind.liveTranscription,
      endpoint: 'wss://api.deepgram.com/v1/listen',
      model: 'nova-3',
      models: <String>['nova-3', 'nova-2'],
      language: 'pl',
      tokenHint: 'Deepgram API key',
    ),
    ProviderPreset(
      name: 'Soniox',
      kind: ProfileKind.liveTranscription,
      endpoint: 'wss://stt-rt.soniox.com/transcribe-websocket',
      model: 'stt-rt-v6',
      models: <String>['stt-rt-v6'],
      language: 'pl',
      tokenHint: 'Soniox API key',
    ),
    ProviderPreset(
      name: 'ElevenLabs Scribe realtime',
      kind: ProfileKind.liveTranscription,
      endpoint: 'wss://api.elevenlabs.io/v1/speech-to-text/realtime',
      model: 'scribe_v2_realtime',
      models: <String>['scribe_v2_realtime'],
      language: 'pl',
      tokenHint: 'ElevenLabs API key',
    ),
    ProviderPreset(
      name: 'OpenAI live transcribe',
      kind: ProfileKind.liveTranscription,
      endpoint: 'wss://api.openai.com/v1/realtime?intent=transcription',
      model: 'gpt-live-transcribe',
      models: <String>['gpt-live-transcribe'],
      tokenHint: 'OpenAI API key (sk-…) — Polish support is unconfirmed',
    ),
  ];
}
