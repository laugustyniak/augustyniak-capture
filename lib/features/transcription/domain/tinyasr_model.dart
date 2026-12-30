import 'whisper_model.dart';

/// The TinyASR language packs this app offers.
///
/// The files are tracked in the engine's own repository and fetched from the
/// **same commit `native/tinyasr.cmake` builds** (`AUG_TINYASR_REF`): the model
/// format is versioned with the library and has already changed once. Each
/// `sha256` is of the gzipped file as served.
class TinyAsrModelCatalog {
  const TinyAsrModelCatalog._();

  static const String _base =
      'https://raw.githubusercontent.com/dkaraush/tinyasr/'
      'c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models';

  /// Every pack needs it: the engine segments speech with it.
  static final WhisperModel vad = WhisperModel(
    id: 'tinyasr-silero-vad',
    label: 'Silero VAD',
    url: Uri.parse('$_base/silero_vad.onnx.gz'),
    sha256: '4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13',
    approximateBytes: 2 * 1024 * 1024,
    note: 'Voice activity detection for TinyASR.',
    fileName: 'silero_vad.onnx',
    gzipped: true,
  );

  static final List<WhisperModel> all = <WhisperModel>[
    WhisperModel(
      id: 'tinyasr-pl-cs-sk',
      label: 'TinyASR Polish',
      url: Uri.parse('$_base/pl-cs-sk.tzf.gz'),
      sha256:
          '571550b959e5214de3d8426db75cf108eda63bb532795200c32f0838fbb91849',
      approximateBytes: 32 * 1024 * 1024,
      note: 'Much faster and lighter than Whisper. Also Czech and Slovak.',
      fileName: 'tinyasr-pl-cs-sk.tzf',
      gzipped: true,
      companion: vad,
      language: 'pl',
    ),
  ];
}

/// Every installable model across both engines, for the store that looks one up
/// by the id a profile holds.
class LocalModelCatalog {
  const LocalModelCatalog._();

  /// Companions are not listed: they are never chosen on their own.
  static final List<WhisperModel> all = <WhisperModel>[
    ...WhisperModelCatalog.all,
    ...TinyAsrModelCatalog.all,
  ];

  static WhisperModel? byId(String id) {
    if (id == TinyAsrModelCatalog.vad.id) return TinyAsrModelCatalog.vad;
    for (final WhisperModel model in all) {
      if (model.id == id) return model;
    }
    return null;
  }
}
