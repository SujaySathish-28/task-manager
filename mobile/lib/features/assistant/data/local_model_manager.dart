import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'local_model_manifest.dart';

typedef LocalModelRootProvider = Future<Directory> Function();

/// Raised when a model cannot be downloaded, extracted, or verified.
class LocalModelException implements Exception {
  const LocalModelException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// Downloads, verifies, and installs the on-device voice models.
///
/// Models are stored under the app's private support directory
/// (`local_models/<model id>/...`). Every artifact is downloaded to a
/// temporary file, checked against the manifest size and SHA-256, optionally
/// extracted from a `.tar.bz2` archive, and then the installed files are
/// verified before the model is marked ready.
class LocalModelManager extends ChangeNotifier {
  LocalModelManager({
    List<LocalModelSpec>? specs,
    LocalModelRootProvider? rootProvider,
    http.Client? client,
  }) : _specs = specs ?? defaultLocalModelSpecs,
       _rootProvider = rootProvider ?? _defaultRootDirectory,
       _client = client ?? http.Client(),
       _ownsClient = client == null,
       _states = {};

  static Future<Directory> _defaultRootDirectory() async {
    final support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'local_models'));
  }

  static const List<LocalModelId> pipelineDownloadOrder = [
    LocalModelId.vad,
    LocalModelId.whisper,
    LocalModelId.piper,
    LocalModelId.llm,
  ];

  final List<LocalModelSpec> _specs;
  final LocalModelRootProvider _rootProvider;
  final http.Client _client;
  final bool _ownsClient;
  final Map<LocalModelId, LocalModelState> _states;
  final Map<LocalModelId, Future<void>> _inFlight = {};

  Directory? _rootDir;
  String? _rootPath;
  Future<void>? _initializeFuture;
  bool _disposed = false;

  List<LocalModelSpec> get specs => _specs;

  Map<LocalModelId, LocalModelState> get states => Map.unmodifiable(_states);

  LocalModelState stateFor(LocalModelId id) =>
      _states[id] ?? LocalModelState.initial(id);

  LocalModelSpec specFor(LocalModelId id) =>
      _specs.firstWhere((spec) => spec.id == id);

  bool isReady(LocalModelId id) =>
      _states[id]?.status == LocalModelInstallStatus.ready;

  bool get isBusy => _inFlight.isNotEmpty;

  /// Installed model directory root. Available once [initialize] has run.
  String? get rootPath => _rootPath;

  String filePath(LocalModelId id, String relativePath) {
    final root = _rootPath;
    if (root == null) {
      throw StateError('LocalModelManager has not been initialized.');
    }
    return p.join(root, id.name, relativePath);
  }

  /// Directory that holds all installed files for [id].
  String directoryPath(LocalModelId id) {
    final root = _rootPath;
    if (root == null) {
      throw StateError('LocalModelManager has not been initialized.');
    }
    return p.join(root, id.name);
  }

  Future<void> initialize() {
    return _initializeFuture ??= _initialize();
  }

  Future<void> _initialize() async {
    for (final spec in _specs) {
      _states[spec.id] = spec.bundled
          ? LocalModelState(
              id: spec.id,
              status: LocalModelInstallStatus.ready,
              progress: 1,
              message: 'Bundled with the app.',
            )
          : LocalModelState.initial(spec.id);
    }
    _notify();

    final Directory root;
    try {
      root = await _resolveRoot();
    } catch (_) {
      for (final spec in _specs.where((spec) => !spec.bundled)) {
        _setState(
          LocalModelState(
            id: spec.id,
            status: LocalModelInstallStatus.error,
            message: 'Could not access app storage for on-device models.',
            errorCode: 'storage_unavailable',
          ),
        );
      }
      return;
    }

    for (final spec in _specs) {
      if (spec.bundled) continue;
      _setState(
        LocalModelState(
          id: spec.id,
          status: LocalModelInstallStatus.checking,
          message: 'Checking installed files…',
        ),
      );
      try {
        final installed = await _verifySpecInDir(
          spec,
          Directory(p.join(root.path, spec.id.name)),
          verifyHashes: true,
        );
        if (installed) {
          _setState(
            LocalModelState(
              id: spec.id,
              status: LocalModelInstallStatus.ready,
              progress: 1,
              receivedBytes: spec.downloadBytes,
              totalBytes: spec.downloadBytes,
              message: 'Ready',
            ),
          );
        } else {
          _setState(
            LocalModelState(
              id: spec.id,
              status: LocalModelInstallStatus.notInstalled,
              message: 'Not downloaded yet',
            ),
          );
        }
      } catch (_) {
        _setState(
          LocalModelState(
            id: spec.id,
            status: LocalModelInstallStatus.error,
            message: 'Could not verify the installed files.',
            errorCode: 'verify_failed',
          ),
        );
      }
    }
  }

  Future<Directory> _resolveRoot() async {
    final cached = _rootDir;
    if (cached != null) return cached;
    final dir = await _rootProvider();
    await dir.create(recursive: true);
    _rootDir = dir;
    _rootPath = dir.path;
    return dir;
  }

  /// Ensures [id] is fully installed, downloading and verifying it if needed.
  ///
  /// Concurrent calls for the same model share a single operation. Failures
  /// are recorded on [stateFor] and rethrown as [LocalModelException].
  Future<void> ensureReady(LocalModelId id) async {
    if (_disposed) {
      throw const LocalModelException('disposed', 'Model manager was closed.');
    }
    final spec = specFor(id);
    if (spec.bundled) {
      _setState(
        LocalModelState(
          id: id,
          status: LocalModelInstallStatus.ready,
          progress: 1,
          message: 'Bundled with the app.',
        ),
      );
      return;
    }

    await initialize();
    if (_disposed) {
      throw const LocalModelException('disposed', 'Model manager was closed.');
    }
    if (isReady(id)) return;

    final existing = _inFlight[id];
    if (existing != null) return existing;

    final future = _install(spec);
    _inFlight[id] = future;
    try {
      await future;
    } finally {
      _inFlight.remove(id);
    }
  }

  /// Convenience wrapper that returns false instead of throwing.
  Future<bool> downloadModel(LocalModelId id) async {
    try {
      await ensureReady(id);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Downloads every pipeline model in order (VAD → Whisper → Piper → LLM).
  Future<void> ensureAllReady({List<LocalModelId>? order}) async {
    for (final id in order ?? pipelineDownloadOrder) {
      await ensureReady(id);
    }
  }

  /// Re-checks installed files and refreshes statuses.
  Future<void> verifyInstalled() async {
    final root = await _resolveRoot();
    for (final spec in _specs) {
      if (spec.bundled) continue;
      if (_inFlight.containsKey(spec.id)) continue;
      final ok = await _verifySpecInDir(
        spec,
        Directory(p.join(root.path, spec.id.name)),
        verifyHashes: true,
      );
      _setState(
        ok
            ? LocalModelState(
                id: spec.id,
                status: LocalModelInstallStatus.ready,
                progress: 1,
                receivedBytes: spec.downloadBytes,
                totalBytes: spec.downloadBytes,
                message: 'Ready',
              )
            : LocalModelState(
                id: spec.id,
                status: LocalModelInstallStatus.notInstalled,
                message: 'Not downloaded yet',
              ),
      );
    }
  }

  Future<void> _install(LocalModelSpec spec) async {
    final root = await _resolveRoot();
    final dir = Directory(p.join(root.path, spec.id.name));
    final totalExpected = spec.downloadBytes;

    try {
      _setState(
        LocalModelState(
          id: spec.id,
          status: LocalModelInstallStatus.checking,
          message: 'Preparing download…',
        ),
      );
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      await dir.create(recursive: true);

      var completedBytes = 0;
      for (final artifact in spec.artifacts) {
        if (_disposed) {
          throw const LocalModelException(
            'disposed',
            'Model download was cancelled.',
          );
        }
        final target = File(p.join(dir.path, artifact.fileName));
        if (await target.exists()) await target.delete();

        final expectedArtifactBytes = artifact.expectedBytes;
        final totalBytes = totalExpected > 0
            ? totalExpected
            : completedBytes + expectedArtifactBytes;

        debugPrint(
          '[LocalModelManager] Downloading ${spec.id.name} from ${artifact.url}',
        );
        await _downloadArtifact(
          spec,
          artifact,
          target,
          completedBytes: completedBytes,
          totalBytes: totalBytes,
        );

        final actualLength = await target.length();
        if (expectedArtifactBytes > 0 &&
            actualLength != expectedArtifactBytes) {
          throw LocalModelException(
            'size_mismatch',
            'Download of ${spec.title} was incomplete. Check your connection '
                'and try again.',
          );
        }

        final expectedSha = artifact.expectedSha256;
        if (expectedSha != null && expectedSha.isNotEmpty) {
          _setState(
            LocalModelState(
              id: spec.id,
              status: LocalModelInstallStatus.verifying,
              progress: totalBytes > 0
                  ? (completedBytes / totalBytes).clamp(0.0, 0.999).toDouble()
                  : 0,
              receivedBytes: completedBytes,
              totalBytes: totalBytes,
              message: 'Verifying ${spec.title}…',
            ),
          );
          final digest = await _sha256File(target);
          if (digest.toLowerCase() != expectedSha.toLowerCase()) {
            throw LocalModelException(
              'checksum_mismatch',
              'Verification failed for ${spec.title}. Please retry the download.',
            );
          }
        }

        if (artifact.extractArchive) {
          _setState(
            LocalModelState(
              id: spec.id,
              status: LocalModelInstallStatus.extracting,
              progress: totalBytes > 0
                  ? (completedBytes / totalBytes).clamp(0.0, 0.999).toDouble()
                  : 0,
              receivedBytes: completedBytes,
              totalBytes: totalBytes,
              message: 'Extracting ${spec.title}…',
            ),
          );
          debugPrint('[LocalModelManager] Extracting ${target.path}');
          await _extractTarBz2(target.path, dir.path);
          if (await target.exists()) await target.delete();
        } else {
          final relative = artifact.singleFileRelativePath;
          if (relative == null || relative.isEmpty) {
            throw LocalModelException(
              'invalid_artifact',
              'The manifest is missing a destination for ${spec.title}.',
            );
          }
          final destination = File(p.join(dir.path, relative));
          await destination.parent.create(recursive: true);
          if (await destination.exists()) await destination.delete();
          await target.rename(destination.path);
        }

        completedBytes += expectedArtifactBytes > 0
            ? expectedArtifactBytes
            : actualLength;
        final progress = totalBytes > 0
            ? (completedBytes / totalBytes).clamp(0.0, 1.0).toDouble()
            : 0.0;
        _setState(
          LocalModelState(
            id: spec.id,
            status: LocalModelInstallStatus.downloading,
            progress: progress >= 1 ? 0.999 : progress,
            receivedBytes: completedBytes,
            totalBytes: totalBytes,
            message: 'Downloading ${spec.title}…',
          ),
        );
      }

      // Archives ship extra demo files and alternate precision weights. Drop
      // anything not listed in the manifest so storage stays bounded.
      await _cleanupExtras(spec, dir);

      _setState(
        LocalModelState(
          id: spec.id,
          status: LocalModelInstallStatus.verifying,
          progress: 1,
          receivedBytes: totalExpected,
          totalBytes: totalExpected,
          message: 'Verifying installed files…',
        ),
      );
      final valid = await _verifySpecInDir(spec, dir, verifyHashes: true);
      if (!valid) {
        throw LocalModelException(
          'verification_failed',
          '${spec.title} failed verification after download.',
        );
      }

      debugPrint('[LocalModelManager] ${spec.id.name} is ready');
      _setState(
        LocalModelState(
          id: spec.id,
          status: LocalModelInstallStatus.ready,
          progress: 1,
          receivedBytes: totalExpected,
          totalBytes: totalExpected,
          message: 'Ready',
        ),
      );
    } catch (error) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {
        // A partial directory is cleaned up on the next attempt.
      }
      final isKnown = error is LocalModelException;
      final code = isKnown
          ? error.code
          : error is TimeoutException
          ? 'timeout'
          : 'download_failed';
      final message = isKnown
          ? error.message
          : error is TimeoutException
          ? '${spec.title} download timed out. Check your connection and try again.'
          : 'Could not download ${spec.title}. Check your connection and try again.';
      debugPrint('[LocalModelManager] ${spec.id.name} failed: $message');
      _setState(
        LocalModelState(
          id: spec.id,
          status: LocalModelInstallStatus.error,
          message: message,
          errorCode: code,
        ),
      );
      if (isKnown) rethrow;
      throw LocalModelException(code, message);
    }
  }

  Future<void> _downloadArtifact(
    LocalModelSpec spec,
    LocalModelArtifact artifact,
    File target, {
    required int completedBytes,
    required int totalBytes,
  }) async {
    final request = http.Request('GET', Uri.parse(artifact.url))
      ..followRedirects = true
      ..headers.addAll(const {
        'User-Agent': 'Taskflow-Mobile/1.0 (Android)',
        'Accept': '*/*',
      });
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 45));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      try {
        await response.stream.drain<void>();
      } catch (_) {}
      throw LocalModelException(
        'http_${response.statusCode}',
        'Download failed (HTTP ${response.statusCode}). Please try again.',
      );
    }

    final expectedTotal = totalBytes > 0
        ? totalBytes
        : (response.contentLength ?? 0) + completedBytes;
    final sink = target.openWrite();
    var received = 0;
    var lastNotifiedBytes = 0;
    var lastNotifyAt = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 60),
      )) {
        if (_disposed) {
          throw const LocalModelException(
            'disposed',
            'Model download was cancelled.',
          );
        }
        sink.add(chunk);
        received += chunk.length;
        final absolute = completedBytes + received;
        final now = DateTime.now();
        if (absolute - lastNotifiedBytes >= 512 * 1024 ||
            now.difference(lastNotifyAt).inMilliseconds >= 200) {
          lastNotifiedBytes = absolute;
          lastNotifyAt = now;
          final progress = expectedTotal > 0
              ? (absolute / expectedTotal).clamp(0.0, 0.999).toDouble()
              : 0.0;
          _setState(
            LocalModelState(
              id: spec.id,
              status: LocalModelInstallStatus.downloading,
              progress: progress,
              receivedBytes: absolute,
              totalBytes: expectedTotal,
              message: 'Downloading ${spec.title}…',
            ),
          );
        }
      }
      await sink.flush();
      await sink.close();
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      try {
        if (await target.exists()) await target.delete();
      } catch (_) {}
      rethrow;
    }

    final absolute = completedBytes + received;
    final progress = expectedTotal > 0
        ? (absolute / expectedTotal).clamp(0.0, 1.0).toDouble()
        : 1.0;
    _setState(
      LocalModelState(
        id: spec.id,
        status: LocalModelInstallStatus.downloading,
        progress: progress >= 1 ? 0.999 : progress,
        receivedBytes: absolute,
        totalBytes: expectedTotal,
        message: 'Downloading ${spec.title}…',
      ),
    );
  }

  Future<void> _cleanupExtras(LocalModelSpec spec, Directory dir) async {
    final keep = spec.files.map((file) => p.normalize(file.relativePath)).toSet();
    final directories = <Directory>[];
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        final relative = p.normalize(p.relative(entity.path, from: dir.path));
        if (!keep.contains(relative)) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      } else if (entity is Directory) {
        directories.add(entity);
      }
    }
    directories.sort((a, b) => b.path.length.compareTo(a.path.length));
    for (final directory in directories) {
      try {
        if (await directory.list().isEmpty) await directory.delete();
      } catch (_) {}
    }
  }

  Future<bool> _verifySpecInDir(
    LocalModelSpec spec,
    Directory dir, {
    required bool verifyHashes,
  }) async {
    for (final file in spec.files) {
      final installed = File(p.join(dir.path, file.relativePath));
      if (!await installed.exists()) return false;
      final length = await installed.length();
      if (length != file.sizeBytes) return false;
      if (verifyHashes && file.sha256 != null && file.sha256!.isNotEmpty) {
        final digest = await _sha256File(installed);
        if (digest.toLowerCase() != file.sha256!.toLowerCase()) return false;
      }
    }
    return true;
  }

  Future<String> _sha256File(File file) =>
      Isolate.run(() => _sha256Path(file.path));

  void _setState(LocalModelState state) {
    _states[state.id] = state;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_ownsClient) _client.close();
    super.dispose();
  }
}

Future<String> _sha256Path(String path) async {
  final digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
}

Future<void> _extractTarBz2(String archivePath, String outputPath) {
  return Isolate.run(
    () => extractFileToDisk(
      archivePath,
      outputPath,
      verify: true,
      throwOnError: true,
    ),
  );
}

class LocalModelState {
  const LocalModelState({
    required this.id,
    required this.status,
    this.progress = 0,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.message,
    this.errorCode,
  });

  const LocalModelState.initial(this.id, {this.message})
    : status = LocalModelInstallStatus.unknown,
      progress = 0,
      receivedBytes = 0,
      totalBytes = 0,
      errorCode = null;

  final LocalModelId id;
  final LocalModelInstallStatus status;
  final double progress;
  final int receivedBytes;
  final int totalBytes;
  final String? message;
  final String? errorCode;

  bool get isReady => status == LocalModelInstallStatus.ready;

  bool get isBusy =>
      status == LocalModelInstallStatus.checking ||
      status == LocalModelInstallStatus.downloading ||
      status == LocalModelInstallStatus.extracting ||
      status == LocalModelInstallStatus.verifying;
}

enum LocalModelInstallStatus {
  unknown,
  checking,
  notInstalled,
  downloading,
  extracting,
  verifying,
  ready,
  error,
}
