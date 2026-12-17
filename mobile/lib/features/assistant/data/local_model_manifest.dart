/// Manifest for every on-device model used by the local assistant pipeline.
///
/// Large models are deliberately not bundled in the APK. The wake word model
/// is already shipped as an asset by the native service; Whisper, Piper,
/// Silero VAD and the GGUF LLM are downloaded on demand into app-private
/// storage and verified by SHA-256 before use.
library;

enum LocalModelId { wakeWord, whisper, piper, vad, llm }

/// A file that must exist under the local model root once a model is ready.
class LocalModelFile {
  const LocalModelFile({
    required this.relativePath,
    required this.sizeBytes,
    this.sha256,
  });

  final String relativePath;
  final int sizeBytes;
  final String? sha256;
}

/// One downloadable artifact belonging to a model.
///
/// An artifact is either extracted into the model root (`.tar.bz2`) or saved
/// directly at [singleFileRelativePath].
class LocalModelArtifact {
  const LocalModelArtifact({
    required this.url,
    required this.fileName,
    this.extractArchive = false,
    this.archiveSha256,
    this.archiveSizeBytes,
    this.singleFileRelativePath,
    this.singleFileSha256,
    this.singleFileSizeBytes,
  });

  final String url;

  /// Temporary filename used while downloading.
  final String fileName;
  final bool extractArchive;
  final String? archiveSha256;

  /// Expected download size when known. Used for storage estimates and to
  /// reject truncated downloads.
  final int? archiveSizeBytes;
  final String? singleFileRelativePath;
  final String? singleFileSha256;
  final int? singleFileSizeBytes;

  int get expectedBytes => archiveSizeBytes ?? singleFileSizeBytes ?? 0;

  String? get expectedSha256 =>
      extractArchive ? archiveSha256 : singleFileSha256;
}

class LocalModelSpec {
  const LocalModelSpec({
    required this.id,
    required this.title,
    required this.description,
    required this.files,
    this.bundled = false,
    this.artifacts = const [],
    this.version = '1',
  });

  final LocalModelId id;
  final String title;
  final String description;

  /// True for the openWakeWord model compiled into the Android service.
  final bool bundled;
  final List<LocalModelArtifact> artifacts;
  final List<LocalModelFile> files;
  final String version;

  /// Bytes transferred over the network for a fresh install.
  int get downloadBytes => artifacts.fold(0, (sum, a) => sum + a.expectedBytes);

  /// Bytes occupied on disk when installed.
  int get installedBytes => files.fold(0, (sum, f) => sum + f.sizeBytes);

  /// Disk needed for the compressed download plus the extracted model while
  /// installation is in progress.
  int get installPeakBytes => downloadBytes + installedBytes;

  bool get downloadable => !bundled && artifacts.isNotEmpty;
}

/// Stable directory names extracted from the upstream archives.
const String whisperModelDir = 'sherpa-onnx-whisper-tiny.en';
const String piperModelDir = 'vits-piper-en_US-amy-low-int8';
const String lexiconFileName = 'lexicon-en-us.txt';
const String vadModelFileName = 'silero_vad.onnx';
const String llmModelFileName = 'Qwen2.5-0.5B-Instruct-Q4_K_M.gguf';

const String whisperEncoderRelative =
    '$whisperModelDir/tiny.en-encoder.int8.onnx';
const String whisperDecoderRelative =
    '$whisperModelDir/tiny.en-decoder.int8.onnx';
const String whisperTokensRelative =
    '$whisperModelDir/tiny.en-tokens.txt';
const String piperModelRelative = '$piperModelDir/en_US-amy-low.onnx';
const String piperTokensRelative = '$piperModelDir/tokens.txt';

const String whisperArchiveUrl =
    'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-tiny.en.tar.bz2';
const String piperArchiveUrl =
    'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-amy-low-int8.tar.bz2';
const String lexiconUrl =
    'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/lexicon-en-us.txt';
const String sileroVadUrl =
    'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx';
const String llmModelUrl =
    'https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/Qwen2.5-0.5B-Instruct-Q4_K_M.gguf';

/// The default model set. Sizes and hashes were verified against the upstream
/// release artifacts. Keep values in sync with `mobile/README.md`.
const List<LocalModelSpec> defaultLocalModelSpecs = [
  LocalModelSpec(
    id: LocalModelId.wakeWord,
    title: 'Wake word (openWakeWord)',
    description: 'Bundled “Hey Jarvis” detector. No download required.',
    bundled: true,
    files: [],
  ),
  LocalModelSpec(
    id: LocalModelId.vad,
    title: 'Voice activity detection (Silero)',
    description: 'Endpointing and speech/noise filtering on the microphone.',
    artifacts: [
      LocalModelArtifact(
        url: sileroVadUrl,
        fileName: 'silero_vad.onnx.download',
        singleFileRelativePath: vadModelFileName,
        singleFileSha256:
            '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6',
        singleFileSizeBytes: 643854,
      ),
    ],
    files: [
      LocalModelFile(
        relativePath: vadModelFileName,
        sizeBytes: 643854,
        sha256:
            '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6',
      ),
    ],
  ),
  LocalModelSpec(
    id: LocalModelId.whisper,
    title: 'Speech recognition (Whisper tiny.en)',
    description: 'Fully offline int8 Whisper encoder/decoder for English.',
    artifacts: [
      LocalModelArtifact(
        url: whisperArchiveUrl,
        fileName: 'sherpa-onnx-whisper-tiny.en.tar.bz2',
        extractArchive: true,
        archiveSha256:
            '2bd6cf965c8bb3e068ef9fa2191387ee63a9dfa2a4e37582a8109641c20005dd',
        archiveSizeBytes: 118071777,
      ),
    ],
    files: [
      LocalModelFile(
        relativePath: whisperEncoderRelative,
        sizeBytes: 12937772,
        sha256:
            '0ce578b827c94a961aacb8fa14b02f096504b337e5c94be37c36238cbe3e8bc6',
      ),
      LocalModelFile(
        relativePath: whisperDecoderRelative,
        sizeBytes: 89853865,
        sha256:
            '06c0e6ff6348d427e51839219d1c886c18cfdf411e629e33f5e1679bff9c1527',
      ),
      LocalModelFile(
        relativePath: whisperTokensRelative,
        sizeBytes: 835554,
        sha256:
            '306cd27f03c1a714eca7108e03d66b7dc042abe8c258b44c199a7ed9838dd930',
      ),
    ],
  ),
  LocalModelSpec(
    id: LocalModelId.piper,
    title: 'Speech synthesis (Piper Amy low, int8)',
    description: 'Fully offline neural voice with the English lexicon.',
    artifacts: [
      LocalModelArtifact(
        url: piperArchiveUrl,
        fileName: 'vits-piper-en_US-amy-low-int8.tar.bz2',
        extractArchive: true,
        archiveSha256:
            '93070ac9fadf512e56c46bdd0c5d2ce96b424fdc4e683d560167410bd2c4df7d',
        archiveSizeBytes: 21099246,
      ),
      LocalModelArtifact(
        url: lexiconUrl,
        fileName: 'lexicon-en-us.txt.download',
        singleFileRelativePath: lexiconFileName,
        singleFileSha256:
            '8b67ae549a465eee78f92ecb74644ad90c3c58ce65f19c68baf85878a10ef73a',
        singleFileSizeBytes: 6305773,
      ),
    ],
    files: [
      LocalModelFile(
        relativePath: piperModelRelative,
        sizeBytes: 18657565,
        sha256:
            'f1718264d28bf04916d67b388d4954647e0fd56a2093b1a409eae2a287ec8820',
      ),
      LocalModelFile(
        relativePath: piperTokensRelative,
        sizeBytes: 763,
        sha256:
            '42d1a69ed2b91a51928a711aa228ed9f3dc021c6d359a3e9c4f37eb1d20f80bd',
      ),
      LocalModelFile(
        relativePath: lexiconFileName,
        sizeBytes: 6305773,
        sha256:
            '8b67ae549a465eee78f92ecb74644ad90c3c58ce65f19c68baf85878a10ef73a',
      ),
    ],
  ),
  LocalModelSpec(
    id: LocalModelId.llm,
    title: 'Language model (Qwen2.5 0.5B Instruct Q4_K_M)',
    description: 'Quantized GGUF model for offline intent parsing and replies.',
    artifacts: [
      LocalModelArtifact(
        url: llmModelUrl,
        fileName: '$llmModelFileName.download',
        singleFileRelativePath: llmModelFileName,
        singleFileSha256:
            '6eb923e7d26e9cea28811e1a8e852009b21242fb157b26149d3b188f3a8c8653',
        singleFileSizeBytes: 397808192,
      ),
    ],
    files: [
      LocalModelFile(
        relativePath: llmModelFileName,
        sizeBytes: 397808192,
        sha256:
            '6eb923e7d26e9cea28811e1a8e852009b21242fb157b26149d3b188f3a8c8653',
      ),
    ],
  ),
];

LocalModelSpec localModelSpec(LocalModelId id) =>
    defaultLocalModelSpecs.firstWhere((spec) => spec.id == id);

/// Sum of the installed sizes of all downloadable models (~530 MB).
int get totalLocalModelInstalledBytes => defaultLocalModelSpecs
    .where((spec) => !spec.bundled)
    .fold(0, (sum, spec) => sum + spec.installedBytes);

/// Interface for interacting with locally installed voice models.
///
/// Exposes model status, paths, and readiness checks for the on-device pipeline.
