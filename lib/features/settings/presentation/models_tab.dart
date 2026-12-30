import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/provider_profile.dart';
import '../../transcription/data/whisper_model_store.dart';
import 'local_models_section.dart';
import 'settings_controller.dart';

/// Manages provider profiles for both pipeline stages.
///
/// One list, two sections: transcription turns audio into text, enrichment
/// turns that text into a title, a category, a summary and tags. Exactly one
/// profile of each kind is active, and the page shell pushes both services into
/// the recordings controller. They are independent — running transcription with
/// no enrichment profile (or the reverse) is a supported configuration.
class ModelsTab extends StatelessWidget {
  ModelsTab({super.key, required this.controller, WhisperModelStore? modelStore})
    : modelStore = modelStore ?? WhisperModelStore();

  final SettingsController controller;

  /// Injectable for the same reason every other IO seam here is: the widget
  /// suite must not reach `path_provider` or the network. Constructed rather
  /// than nullable, because the section is not optional — a build with no
  /// native engine still manages models, and hiding the whole thing would make
  /// "cannot run one" indistinguishable from "this build has no such feature".
  final WhisperModelStore modelStore;

  @override
  Widget build(BuildContext context) {
    final List<ProviderProfile> profiles = controller.profiles;

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 40),
        children: <Widget>[
          ConsoleHeader(
            title: 'Models',
            trailing:
                '${profiles.length} ${profiles.length == 1 ? 'profile' : 'profiles'}',
          ),
          const SizedBox(height: 18),
          if (controller.error != null) ErrorBanner(message: controller.error!),
          ..._section(context, ProfileKind.transcription),
          const SizedBox(height: 22),
          ..._section(context, ProfileKind.enrichment),
          const SizedBox(height: 22),
          ..._section(context, ProfileKind.liveTranscription),
          const SizedBox(height: 22),
          // Last of the three: it is the newest, and the two remote sections
          // are what an existing install is here to edit.
          LocalModelsSection(controller: controller, store: modelStore),
          const SizedBox(height: 14),
          // Three states: encrypted and available; encrypted but locked; or
          // secure storage unavailable, where existing legacy plaintext
          // tokens remain usable but new credentials are refused.
          if (controller.sealedTokensUnreadable)
            ErrorBanner(
              message:
                  'Stored tokens are encrypted and cannot be decrypted — the '
                  'master key was unreachable this launch, so requests go out '
                  'with no key and providers answer 401. Nothing is lost: they '
                  'open again once the key can be read.'
                  '${controller.tokenEncryptionIssue == null ? '' : '\n${controller.tokenEncryptionIssue}'}',
            )
          else
            ConsoleCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.lock_outline,
                    size: 16,
                    color: controller.tokenEncryptionActive
                        ? Console.accent
                        : Console.amber,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      controller.tokenEncryptionActive
                          ? 'Tokens are encrypted at rest (AES-256-GCM). The '
                                'master key is held in the OS keyring.'
                          // The reason is appended rather than replacing the
                          // sentence: what it costs the user comes first, and
                          // the key store's own words are what makes the
                          // difference between "nothing to read here" and a
                          // real bug findable at all. Null until initialize()
                          // has made the cipher try.
                          : 'Secure credential storage is unavailable. New '
                                'tokens will not be saved; existing legacy '
                                'plaintext tokens remain usable until a '
                                'master key can be read or created.'
                                '${controller.tokenEncryptionIssue == null ? '' : '\n${controller.tokenEncryptionIssue}'}',
                      style: TextStyle(
                        color: Console.mutedSoft,
                        fontSize: 11,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// One kind's block: its active-profile card, its profiles, its add button.
  /// Everything below the kind switch is shared — the two stages differ only in
  /// which controller setter a tap reaches and which copy the empty state shows.
  List<Widget> _section(BuildContext context, ProfileKind kind) {
    final List<ProviderProfile> profiles = controller.profilesOfKind(kind);
    final String? activeId = switch (kind) {
      ProfileKind.transcription => controller.settings.activeProfileId,
      ProfileKind.enrichment => controller.settings.activeEnrichmentProfileId,
      ProfileKind.liveTranscription => controller.settings.activeLiveProfileId,
      ProfileKind.localWhisper || ProfileKind.localTinyAsr => null,
    };
    final ProviderProfile? active = switch (kind) {
      ProfileKind.transcription => controller.activeProfile,
      ProfileKind.enrichment => controller.activeEnrichmentProfile,
      ProfileKind.liveTranscription => controller.activeLiveProfile,
      ProfileKind.localWhisper || ProfileKind.localTinyAsr => null,
    };

    return <Widget>[
      _ActiveProfileCard(profile: active, kind: kind),
      const SizedBox(height: 18),
      SectionHeader(title: kind.label, trailing: '${profiles.length} ITEMS'),
      const SizedBox(height: 12),
      if (profiles.isEmpty)
        EmptyPanel(
          icon: switch (kind) {
            ProfileKind.enrichment => Icons.auto_awesome,
            ProfileKind.liveTranscription => Icons.graphic_eq,
            _ => Icons.memory_outlined,
          },
          title: switch (kind) {
            ProfileKind.enrichment => 'No enrichment profiles.',
            ProfileKind.liveTranscription => 'No live dictation profiles.',
            _ => 'No transcription profiles.',
          },
          blurb: switch (kind) {
            ProfileKind.enrichment =>
              'Add a profile to have finished items named and categorised — '
                  'it also powers image OCR, so pick a vision-capable model. '
                  'Without one, items are captured as usual, just left '
                  'untitled, and images fall back to local OCR on desktop.',
            ProfileKind.liveTranscription =>
              'Add a profile to see the transcript appear while you speak. '
                  'The audio is still saved first, and if the live stream '
                  'fails the take is transcribed after you stop.',
            _ =>
              'Add a profile to enable transcription. Recording works '
                  'without one — audio is always saved locally.',
          },
        )
      else
        ...profiles.map(
          (ProviderProfile profile) => Padding(
            padding: const EdgeInsets.only(bottom: 11),
            child: _ProfileCard(
              profile: profile,
              isActive: profile.id == activeId,
              onActivate: () => switch (kind) {
                ProfileKind.enrichment => controller.setActiveEnrichmentProfile(
                  profile.id,
                ),
                ProfileKind.liveTranscription => controller.setActiveLiveProfile(
                  profile.id,
                ),
                _ => controller.setActiveProfile(profile.id),
              },
              onEdit: () => _openEditor(context, kind, existing: profile),
              onDelete: () => _confirmDelete(context, profile),
            ),
          ),
        ),
      const SizedBox(height: 16),
      FilledButton.icon(
        onPressed: () => _openEditor(context, kind),
        style: FilledButton.styleFrom(
          backgroundColor: Console.accent,
          foregroundColor: Console.ink,
          padding: const EdgeInsets.symmetric(vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        icon: const Icon(Icons.add),
        label: Text(
          switch (kind) {
            ProfileKind.enrichment => 'ADD ENRICHMENT PROFILE',
            ProfileKind.liveTranscription => 'ADD LIVE DICTATION PROFILE',
            _ => 'ADD TRANSCRIPTION PROFILE',
          },
          style: const TextStyle(
            fontWeight: FontWeight.w900,
            letterSpacing: .5,
          ),
        ),
      ),
    ];
  }

  Future<void> _openEditor(
    BuildContext context,
    ProfileKind kind, {
    ProviderProfile? existing,
  }) async {
    final _ProfileDraft? draft = await showModalBottomSheet<_ProfileDraft>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Console.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (BuildContext sheetContext) => ConsolePaletteScope(
        builder: (BuildContext context) =>
            _ProfileEditorSheet(kind: kind, existing: existing),
      ),
    );
    if (draft == null) return;

    if (existing == null) {
      await controller.addProfile(
        name: draft.name,
        endpoint: draft.endpoint,
        kind: kind,
        model: draft.model,
        language: draft.language,
        bearerToken: draft.bearerToken,
      );
    } else {
      await controller.updateProfile(
        existing.copyWith(
          name: draft.name,
          endpoint: draft.endpoint,
          model: draft.model,
          language: draft.language,
          bearerToken: draft.bearerToken,
          clearModel: draft.model == null,
          clearLanguage: draft.language == null,
          clearBearerToken: draft.bearerToken == null,
        ),
      );
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    ProviderProfile profile,
  ) async {
    final bool confirmed = await confirmDestructive(
      context,
      title: 'Delete profile?',
      message:
          '"${profile.name}" will be removed. Recordings and transcripts '
          'stay untouched.',
      confirmLabel: 'DELETE',
    );
    if (confirmed) {
      await controller.deleteProfile(profile.id);
    }
  }
}

class _ActiveProfileCard extends StatelessWidget {
  const _ActiveProfileCard({required this.profile, required this.kind});

  final ProviderProfile? profile;
  final ProfileKind kind;

  @override
  Widget build(BuildContext context) {
    final ProviderProfile? item = profile;
    return ConsoleCard(
      accent: item == null ? Console.border : Console.accent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              ConsoleIconTile(
                icon: item == null ? Icons.cloud_off : Icons.memory,
                color: item == null ? Console.muted : Console.accent,
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      item?.name ??
                          switch (kind) {
                            ProfileKind.enrichment => 'Enrichment disabled',
                            ProfileKind.liveTranscription =>
                              'Live dictation disabled',
                            _ => 'Transcription disabled',
                          },
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item?.host ?? 'No active profile',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Console.mutedSoft, fontSize: 10),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: <Widget>[
              StatusPill(
                label: item == null ? 'NOT CONFIGURED' : 'ACTIVE PROVIDER',
                color: item == null ? Console.amber : Console.accent,
              ),
              if (item?.model != null)
                StatusPill(
                  label: item!.model!.toUpperCase(),
                  color: Console.green,
                ),
              // Only the speech kinds send a language hint; the enrichment
              // prompt asks the model to answer in the language of the input.
              if (kind != ProfileKind.enrichment && item?.language != null)
                StatusPill(
                  label: 'LANG ${item!.language!.toUpperCase()}',
                  color: Console.green,
                ),
              if (kind == ProfileKind.enrichment &&
                  item != null &&
                  !item.supportsVision)
                StatusPill(label: 'NO OCR', color: Console.amber),
              // `usableBearerToken`, not `bearerToken`: a still-sealed blob is
              // not null but is dropped before the Authorization header, so a
              // green TOKEN SET would promise exactly the thing that is
              // failing — and sit next to the banner saying so.
              if (item?.usableBearerToken != null)
                StatusPill(label: 'TOKEN SET', color: Console.green)
              else if (item?.bearerToken != null)
                StatusPill(label: 'TOKEN LOCKED', color: Console.red),
              // The active profile is the one actually sending requests, so
              // the warning belongs beside TOKEN SET rather than only on the
              // card further down the tab.
              if (item?.usesInsecureTransport ?? false)
                StatusPill(
                  label: item!.kind == ProfileKind.liveTranscription
                      ? 'BLOCKED · USE WSS'
                      : 'BLOCKED · USE HTTPS',
                  color: Console.red,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.profile,
    required this.isActive,
    required this.onActivate,
    required this.onEdit,
    required this.onDelete,
  });

  final ProviderProfile profile;
  final bool isActive;
  final VoidCallback onActivate;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return ConsoleCard(
      accent: isActive ? Console.accent : Console.border,
      child: Row(
        children: <Widget>[
          Semantics(
            button: true,
            selected: isActive,
            label: 'Set profile as active',
            child: InkResponse(
              onTap: onActivate,
              radius: 24,
              child: Icon(
                isActive
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                color: isActive ? Console.accent : Console.muted,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  profile.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  profile.hasEndpoint ? profile.endpoint : 'No endpoint',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: profile.hasEndpoint
                        ? Console.mutedSoft
                        : Console.amber,
                    fontSize: 10,
                  ),
                ),
                if (profile.model != null ||
                    profile.usesInsecureTransport ||
                    (profile.kind == ProfileKind.enrichment &&
                        !profile.supportsVision))
                  ...<Widget>[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        if (profile.model != null)
                          StatusPill(
                            label: profile.model!.toUpperCase(),
                            color: Console.muted,
                          ),
                        if (profile.kind == ProfileKind.enrichment &&
                            !profile.supportsVision)
                          StatusPill(label: 'NO OCR', color: Console.amber),
                        if (profile.usesInsecureTransport)
                          StatusPill(
                            label: profile.kind == ProfileKind.liveTranscription
                                ? 'BLOCKED · USE WSS'
                                : 'BLOCKED · USE HTTPS',
                            color: Console.red,
                          ),
                      ],
                    ),
                  ],
              ],
            ),
          ),
          IconButton(
            onPressed: onEdit,
            icon: const Icon(Icons.edit_outlined, size: 19),
            color: Console.muted,
            tooltip: 'Edit',
          ),
          IconButton(
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline, size: 19),
            color: Console.redSoft,
            tooltip: 'Delete',
          ),
        ],
      ),
    );
  }
}

/// Values returned by the editor sheet. Null fields mean "clear this field".
class _ProfileDraft {
  const _ProfileDraft({
    required this.name,
    required this.endpoint,
    this.model,
    this.language,
    this.bearerToken,
  });

  final String name;
  final String endpoint;
  final String? model;
  final String? language;
  final String? bearerToken;
}

class _ProfileEditorSheet extends StatefulWidget {
  const _ProfileEditorSheet({required this.kind, this.existing});

  final ProfileKind kind;
  final ProviderProfile? existing;

  @override
  State<_ProfileEditorSheet> createState() => _ProfileEditorSheetState();
}

class _ProfileEditorSheetState extends State<_ProfileEditorSheet> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _endpoint;
  late final TextEditingController _model;
  late final TextEditingController _language;
  late final TextEditingController _token;
  bool _obscureToken = true;
  ProviderPreset? _selectedPreset;

  @override
  void initState() {
    super.initState();
    final ProviderProfile? existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    _endpoint = TextEditingController(text: existing?.endpoint ?? '');
    _model = TextEditingController(text: existing?.model ?? '');
    _language = TextEditingController(text: existing?.language ?? '');
    _token = TextEditingController(text: existing?.bearerToken ?? '');
    // Model suggestions and the token hint follow the endpoint's host, so a
    // hand-typed endpoint updates them too, not just a preset tap.
    _endpoint.addListener(_onEndpointChanged);
    _model.addListener(_onEndpointChanged);
  }

  void _onEndpointChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _endpoint.removeListener(_onEndpointChanged);
    _model.removeListener(_onEndpointChanged);
    _name.dispose();
    _endpoint.dispose();
    _model.dispose();
    _language.dispose();
    _token.dispose();
    super.dispose();
  }

  void _applyPreset(ProviderPreset preset) {
    setState(() {
      _selectedPreset = preset;
      if (_name.text.trim().isEmpty) _name.text = preset.name;
      _endpoint.text = preset.endpoint;
      _model.text = preset.model ?? '';
      if (preset.language != null) _language.text = preset.language!;
    });
  }

  /// The preset whose model suggestions and token hint apply right now: the
  /// one explicitly picked, else — so that *editing* a profile still offers
  /// them — the first same-kind preset whose endpoint host matches what is in
  /// the endpoint field.
  ProviderPreset? get _matchedPreset {
    if (_selectedPreset != null) return _selectedPreset;
    final Uri? uri = Uri.tryParse(_endpoint.text.trim());
    final String host = uri?.host ?? '';
    if (host.isEmpty) return null;
    for (final ProviderPreset preset in ProviderPreset.all) {
      if (preset.kind != widget.kind) continue;
      if (Uri.tryParse(preset.endpoint)?.host == host) return preset;
    }
    return null;
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    Navigator.of(context).pop(
      _ProfileDraft(
        name: _name.text.trim(),
        endpoint: _endpoint.text.trim(),
        model: _nullIfBlank(_model.text),
        language: _nullIfBlank(_language.text),
        bearerToken: _nullIfBlank(_token.text),
      ),
    );
  }

  static String? _nullIfBlank(String value) {
    final String trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @override
  Widget build(BuildContext context) {
    final bool isEdit = widget.existing != null;
    final bool isEnrichment = widget.kind == ProfileKind.enrichment;
    // Only the presets that speak this stage's protocol: a chat endpoint cannot
    // transcribe, and a Whisper endpoint cannot classify.
    final List<ProviderPreset> presets = ProviderPreset.all
        .where((ProviderPreset preset) => preset.kind == widget.kind)
        .toList();
    return Padding(
      padding: EdgeInsets.only(
        left: 18,
        right: 18,
        top: 18,
        bottom: MediaQuery.of(context).viewInsets.bottom + 18,
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '${isEdit ? 'EDIT' : 'NEW'} '
                '${switch (widget.kind) {
                  ProfileKind.enrichment => 'ENRICHMENT',
                  ProfileKind.liveTranscription => 'LIVE DICTATION',
                  _ => 'TRANSCRIPTION',
                }} PROFILE',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.1,
                  color: Console.muted,
                ),
              ),
              const SizedBox(height: 14),
              if (!isEdit) ...<Widget>[
                SizedBox(
                  height: 34,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: presets.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (BuildContext context, int index) {
                      final ProviderPreset preset = presets[index];
                      return ActionChip(
                        onPressed: () => _applyPreset(preset),
                        label: Text(preset.name),
                        labelStyle: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: Console.textSoft,
                        ),
                        backgroundColor: Console.surfaceRaised,
                        side: BorderSide.none,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 14),
              ],
              _SheetField(
                controller: _name,
                label: 'Name',
                hint: switch (widget.kind) {
                  ProfileKind.enrichment => 'e.g. OpenAI GPT-4o mini',
                  ProfileKind.liveTranscription => 'e.g. Deepgram Nova-3',
                  _ => 'e.g. OpenAI Whisper',
                },
                validator: (String? value) =>
                    (value == null || value.trim().isEmpty)
                    ? 'Enter a profile name.'
                    : null,
              ),
              _SheetField(
                controller: _endpoint,
                label: 'Endpoint',
                hint: switch (widget.kind) {
                  ProfileKind.enrichment => 'https://…/v1/chat/completions',
                  ProfileKind.liveTranscription => 'wss://…',
                  _ => 'https://…/v1/audio/transcriptions',
                },
                keyboardType: TextInputType.url,
                validator: (String? value) {
                  final String text = (value ?? '').trim();
                  if (text.isEmpty) return 'Enter an endpoint URL.';
                  final Uri? uri = Uri.tryParse(text);
                  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
                    return 'The URL needs a scheme, e.g. https://host/path';
                  }
                  return null;
                },
              ),
              _SheetField(
                controller: _model,
                label: 'Model',
                hint: switch (widget.kind) {
                  ProfileKind.enrichment => 'gpt-4o-mini (optional)',
                  ProfileKind.liveTranscription => 'nova-3 (optional)',
                  _ => 'whisper-1 (optional)',
                },
              ),
              // Known-good models for the matched provider, as one-tap fills.
              // The field above stays free-text — the list is a suggestion,
              // not a constraint.
              if (_matchedPreset case final ProviderPreset preset
                  when preset.models.isNotEmpty) ...<Widget>[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    for (final String suggestion in preset.models)
                      ActionChip(
                        onPressed: () =>
                            setState(() => _model.text = suggestion),
                        label: Text(suggestion),
                        labelStyle: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: _model.text.trim() == suggestion
                              ? Console.accent
                              : Console.textSoft,
                        ),
                        backgroundColor: Console.surfaceRaised,
                        side: BorderSide.none,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (isEnrichment &&
                  !ProviderProfile(
                    id: 'preview',
                    name: _name.text,
                    endpoint: _endpoint.text,
                    kind: ProfileKind.enrichment,
                    model: _nullIfBlank(_model.text),
                  ).supportsVision) ...<Widget>[
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(Icons.info_outline, size: 14, color: Console.amber),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'This provider or model does not support vision OCR. Image captures will fail until switched to a vision-capable provider (OpenAI, Anthropic, Gemini, or local Ollama with qwen2.5vl/llama3.2-vision).',
                          style: TextStyle(
                            color: Console.amber,
                            fontSize: 11,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              // Speech kinds only: the enrichment prompt already asks the
              // model to answer in the language of the input text.
              if (!isEnrichment)
                _SheetField(
                  controller: _language,
                  label: 'Language',
                  hint: 'pl (optional, ISO-639-1)',
                ),
              _SheetField(
                controller: _token,
                label: 'Token',
                hint: _matchedPreset?.tokenHint ?? 'Bearer token (optional)',
                obscure: _obscureToken,
                suffix: IconButton(
                  // The only control that decides whether a secret is on
                  // screen, and it was the one button in the app with no label
                  // of any kind — a screen reader announced a bare "button".
                  tooltip: _obscureToken ? 'Show token' : 'Hide token',
                  icon: Icon(
                    _obscureToken
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                    color: Console.muted,
                  ),
                  onPressed: () =>
                      setState(() => _obscureToken = !_obscureToken),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('CANCEL'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: Console.accent,
                        foregroundColor: Console.ink,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Text(
                        isEdit ? 'SAVE' : 'ADD',
                        style: const TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ),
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

class _SheetField extends StatelessWidget {
  const _SheetField({
    required this.controller,
    required this.label,
    required this.hint,
    this.validator,
    this.keyboardType,
    this.obscure = false,
    this.suffix,
  });

  final TextEditingController controller;
  final String label;
  final String hint;
  final String? Function(String?)? validator;
  final TextInputType? keyboardType;
  final bool obscure;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        controller: controller,
        validator: validator,
        keyboardType: keyboardType,
        obscureText: obscure,
        style: TextStyle(color: Console.text, fontSize: 13),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(color: Console.muted, fontSize: 12),
          hintText: hint,
          hintStyle: TextStyle(color: Console.muted, fontSize: 12),
          suffixIcon: suffix,
          filled: true,
          fillColor: Console.surfaceRaised,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: Console.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: Console.border),
          ),
        ),
      ),
    );
  }
}
