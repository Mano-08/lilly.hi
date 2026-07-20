import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_gemma/flutter_gemma.dart';
import 'package:flutter_gemma_litertlm/flutter_gemma_litertlm.dart';
import 'package:path_provider/path_provider.dart';

class ModelStorageInfo {
  const ModelStorageInfo({
    required this.canonicalModelId,
    required this.isInstalled,
    required this.installedModels,
    required this.freedBytes,
    required this.duplicatesRemoved,
    required this.orphansRemoved,
  });

  final String canonicalModelId;
  final bool isInstalled;
  final List<String> installedModels;
  final int freedBytes;
  final int duplicatesRemoved;
  final int orphansRemoved;

  String get freedMb => (freedBytes / (1024 * 1024)).toStringAsFixed(1);
}

/// Ensures the Gemma model is installed once, and removes duplicate/orphan files.
class ModelStorageService {
  ModelStorageService._();

  static const canonicalModelId = 'gemma-4-E2B-it.litertlm';
  static const modelUrl =
      'https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm';

  static final _litertlmPattern = RegExp(r'\.litertlm', caseSensitive: false);
  static final _partialPattern = RegExp(
    r'\.(litertlm|bin|task)\.(tmp|part|download|partial)$|\.download$',
    caseSensitive: false,
  );

  static Future<void> initializeGemma() async {
    await FlutterGemma.initialize(
      huggingFaceToken:
          const String.fromEnvironment('HUGGING_FACE_KEY', defaultValue: ''),
      inferenceEngines: [LiteRtLmEngine()],
      maxDownloadRetries: 3,
    );
  }

  /// Remove duplicate registered models and orphan partial downloads.
  static Future<ModelStorageInfo> cleanupStorage() async {
    var freedBytes = 0;
    var duplicatesRemoved = 0;
    var orphansRemoved = 0;

    final installed = await FlutterGemma.listInstalledModels();
    final keepId = _pickCanonical(installed);

    for (final id in installed) {
      if (id == keepId) continue;
      if (_shouldRemoveDuplicate(id, keepId, installed)) {
        freedBytes += await _uninstallModelSafe(id);
        duplicatesRemoved++;
      }
    }

    final orphanResult = await _removeOrphanFiles(keepId: keepId);
    freedBytes += orphanResult.bytes;
    orphansRemoved += orphanResult.count;

    final refreshed = await FlutterGemma.listInstalledModels();
    final isInstalled = refreshed.contains(canonicalModelId) ||
        (keepId != null && refreshed.contains(keepId)) ||
        FlutterGemma.hasActiveModel();

    return ModelStorageInfo(
      canonicalModelId: keepId ?? canonicalModelId,
      isInstalled: isInstalled,
      installedModels: refreshed,
      freedBytes: freedBytes,
      duplicatesRemoved: duplicatesRemoved,
      orphansRemoved: orphansRemoved,
    );
  }

  /// Install only when the model is missing. Skips network download if cached.
  static Future<ModelStorageInfo> ensureModelInstalled({
    void Function(int progress)? onProgress,
  }) async {
    await initializeGemma();

    // Fast path: active model already loaded — nothing to do.
    if (FlutterGemma.hasActiveModel()) {
      debugPrint('[ModelStorage] Active model already loaded — fast path');
      return ModelStorageInfo(
        canonicalModelId: canonicalModelId,
        isInstalled: true,
        installedModels: await FlutterGemma.listInstalledModels(),
        freedBytes: 0,
        duplicatesRemoved: 0,
        orphansRemoved: 0,
      );
    }

    // Check if the model is already fully installed before touching anything.
    // IMPORTANT: Do NOT run cleanupStorage() here — it would delete partial
    // download files (*.litertlm.part) that background_downloader needs to
    // resume an in-progress download, causing it to restart from 0% every launch.
    final installedList = await FlutterGemma.listInstalledModels();
    final isInstalled = installedList.contains(canonicalModelId) ||
        FlutterGemma.hasActiveModel();

    if (isInstalled) {
      debugPrint('[ModelStorage] Using cached model — registering as active (no download)');
      // Run cleanup now that we know the model is fully installed —
      // safe to remove duplicates/orphans at this point.
      final cleanup = await cleanupStorage();
      // installModel().fromNetwork().install() is idempotent:
      // it checks isInstalled(filename) first, skips download if already done,
      // and just calls setActiveModel internally.
      await FlutterGemma.installModel(
        modelType: ModelType.gemma4,
        fileType: ModelFileType.litertlm,
      ).fromNetwork(modelUrl).install();
      return cleanup;
    }

    // Model not installed yet — download it.
    // Skip cleanup entirely during download to preserve the partial file.
    debugPrint('[ModelStorage] Downloading $canonicalModelId...');
    await FlutterGemma.installModel(
      modelType: ModelType.gemma4,
      fileType: ModelFileType.litertlm,
    )
        .fromNetwork(modelUrl)
        .withProgress((progress) => onProgress?.call(progress))
        .install();

    // Cleanup is safe now — download completed successfully.
    final postCleanup = await cleanupStorage();
    return ModelStorageInfo(
      canonicalModelId: canonicalModelId,
      isInstalled: true,
      installedModels: postCleanup.installedModels,
      freedBytes: postCleanup.freedBytes,
      duplicatesRemoved: postCleanup.duplicatesRemoved,
      orphansRemoved: postCleanup.orphansRemoved,
    );
  }

  static String? _pickCanonical(List<String> installed) {
    if (installed.contains(canonicalModelId)) return canonicalModelId;
    for (final id in installed) {
      if (id.toLowerCase().contains('gemma-4') && _litertlmPattern.hasMatch(id)) {
        return id;
      }
    }
    return installed.isNotEmpty ? installed.first : null;
  }

  static bool _shouldRemoveDuplicate(
    String id,
    String? keepId,
    List<String> all,
  ) {
    if (keepId != null && id == keepId) return false;

    final lower = id.toLowerCase();
    if (_partialPattern.hasMatch(lower)) return true;

    // Extra litertlm copies of gemma-family models.
    if (_litertlmPattern.hasMatch(lower) &&
        (lower.contains('gemma') || lower.contains('litert'))) {
      return true;
    }

    // Multiple litertlm files — keep only canonical.
    final litertlmCount = all.where((m) => _litertlmPattern.hasMatch(m)).length;
    if (litertlmCount > 1 && _litertlmPattern.hasMatch(lower)) {
      return true;
    }

    return false;
  }

  static Future<int> _uninstallModelSafe(String modelId) async {
    try {
      final size = await _estimateModelSize(modelId);
      await FlutterGemma.uninstallModel(modelId);
      debugPrint('[ModelStorage] Removed duplicate model: $modelId');
      return size;
    } catch (e) {
      debugPrint('[ModelStorage] Failed to uninstall $modelId: $e');
      return 0;
    }
  }

  static Future<int> _estimateModelSize(String modelId) async {
    var total = 0;
    for (final root in await _storageRoots()) {
      total += await _dirSizeIfNameContains(root, modelId);
    }
    return total;
  }

  static Future<({int bytes, int count})> _removeOrphanFiles({
    String? keepId,
  }) async {
    var bytes = 0;
    var count = 0;

    for (final root in await _storageRoots()) {
      if (!await root.exists()) continue;

      await for (final entity in root.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;

        final name = entity.path.split(Platform.pathSeparator).last.toLowerCase();
        final path = entity.path.toLowerCase();

        final isPartial = _partialPattern.hasMatch(name) || _partialPattern.hasMatch(path);
        final isExtraLitertlm = _litertlmPattern.hasMatch(name) &&
            !name.contains((keepId ?? canonicalModelId).toLowerCase()) &&
            (name.contains('gemma') || name.contains('litertlm'));

        if (!isPartial && !isExtraLitertlm) continue;

        try {
          final len = await entity.length();
          // Only delete large model-sized orphans (>50 MB) or known partials.
          if (isPartial || len > 50 * 1024 * 1024) {
            await entity.delete();
            bytes += len;
            count++;
            debugPrint('[ModelStorage] Deleted orphan: ${entity.path}');
          }
        } catch (e) {
          debugPrint('[ModelStorage] Orphan delete failed: $e');
        }
      }
    }

    return (bytes: bytes, count: count);
  }

  static Future<List<Directory>> _storageRoots() async {
    final roots = <Directory>[];
    try {
      roots.add(await getApplicationDocumentsDirectory());
    } catch (_) {}
    try {
      roots.add(await getApplicationSupportDirectory());
    } catch (_) {}
    try {
      roots.add(await getTemporaryDirectory());
    } catch (_) {}
    return roots;
  }

  static Future<int> _dirSizeIfNameContains(Directory dir, String needle) async {
    var total = 0;
    if (!await dir.exists()) return 0;

    final lowerNeedle = needle.toLowerCase();
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().contains(lowerNeedle)) {
        try {
          total += await entity.length();
        } catch (_) {}
      }
    }
    return total;
  }
}
