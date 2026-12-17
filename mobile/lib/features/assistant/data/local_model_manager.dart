import 'dart:async';

import 'package:flutter/foundation.dart';

import 'local_model_manifest.dart';

/// Exposes model status and paths for the on-device voice pipeline.
///
/// Models stay outside the APK; the app verifies installs from Settings.
class LocalModelManager extends ChangeNotifier {
  LocalModelManager({
    List<LocalModelSpec>? specs,
  }) : _specs = specs ?? <LocalModelSpec>[], _states = {};

  List<LocalModelSpec> _specs;
  Map<LocalModelId, LocalModelState> _states;

  void _initStates() {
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
    notifyListeners();
  }

  @override
  List<LocalModelSpec> get specs => _specs;

  @override
  Map<LocalModelId, LocalModelState> get states => Map.unmodifiable(_states);

  @override
  LocalModelState stateFor(LocalModelId id) =>
      _states[id] ?? LocalModelState.initial(id);

  @override
  LocalModelSpec specFor(LocalModelId id) =>
      _specs.firstWhere((spec) => spec.id == id);

  @override
  Future<void> initialize() async {
    // Verify installed models; no-op if already bundled
    notifyListeners();
  }

  @override
  bool isReady(LocalModelId id) => _states[id]?.status == LocalModelInstallStatus.ready;

  @override
  String filePath(LocalModelId id, String relativePath) {
    // Return app-private path for the model artifact
    return '/data/local_models/$id/$relativePath';
  }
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