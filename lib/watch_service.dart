import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

import '../models/companion_models.dart';
// import 'performance_utils.dart';

typedef ProactiveObservationCallback = void Function(String observation);
typedef FrameResponseCallback = void Function(String response, {required bool fromInstruction});
typedef ShouldSkipFrameCallback = bool Function();
typedef FrameAnalyzer = Future<String> Function({
  required Uint8List imageBytes,
  required String prompt,
  required String systemInstruction,
});
typedef InstructionStaleCallback = void Function();

/// Periodically captures camera frames and asks Gemma what is new or actionable.
class WatchService extends ChangeNotifier {
  WatchService({
    required FrameAnalyzer analyzeFrame,
    required CameraController? camera,
    this.onProactiveObservation,
    this.onFrameResponse,
    this.onInstructionStale,
    this.shouldSkipFrame,
    this.frameInterval = const Duration(seconds: 5),
  })  : _analyzeFrame = analyzeFrame,
        _camera = camera;

  final FrameAnalyzer _analyzeFrame;
  CameraController? _camera;
  final ProactiveObservationCallback? onProactiveObservation;
  final FrameResponseCallback? onFrameResponse;
  final InstructionStaleCallback? onInstructionStale;
  final ShouldSkipFrameCallback? shouldSkipFrame;
  final Duration frameInterval;

  CompanionMode _mode = CompanionMode.fieldCompanion;
  String _sourceLanguage = 'en';
  String _targetLanguage = 'es';

  bool _isWatching = false;
  bool _isAnalyzing = false;
  bool _periodicPaused = false;
  int _frameCount = 0;
  int _analysisGeneration = 0;
  String _lastNote = '';
  String _lastAlerted = '';
  String? _pendingInstruction;
  String? _queuedInstruction;
  Timer? _timer;
  final _uiThrottle = Throttle(const Duration(milliseconds: 800));
  final _recentNotes = LruCache<String>(maxSize: 8);

  final List<String> _contextBuffer = [];
  static const _maxContextFrames = 2;

  bool get isWatching => _isWatching;
  bool get isAnalyzing => _isAnalyzing;
  int get frameCount => _frameCount;
  String get lastNote => _lastNote;

  void updateCamera(CameraController? camera) => _camera = camera;

  void configure({
    required CompanionMode mode,
    required String sourceLanguage,
    required String targetLanguage,
  }) {
    _mode = mode;
    _sourceLanguage = sourceLanguage;
    _targetLanguage = targetLanguage;
  }

  Future<bool> startWatching() async {
    if (_isWatching) return false;

    _isWatching = true;
    _frameCount = 0;
    _lastAlerted = '';
    _contextBuffer.clear();
    _recentNotes.clear();
    _lastNote = 'Watching...';
    notifyListeners();

    if (_mode == CompanionMode.fieldCompanion) {
      _timer = Timer.periodic(frameInterval, (_) {
        if (_isWatching) unawaited(captureFrame());
      });
    }

    return true;
  }

  Future<void> stopWatching() async {
    if (!_isWatching) return;
    _isWatching = false;
    _isAnalyzing = false;
    _periodicPaused = false;
    _pendingInstruction = null;
    _queuedInstruction = null;
    _timer?.cancel();
    _timer = null;
    _contextBuffer.clear();
    _recentNotes.clear();
    notifyListeners();
  }

  /// Invalidate in-flight frame analysis so stale results are dropped.
  void cancelPendingAnalyses() {
    _analysisGeneration++;
    _pendingInstruction = null;
    debugPrint('[WatchService] Cancelled analyses (gen=$_analysisGeneration)');
  }

  void pausePeriodicFrames() => _periodicPaused = true;

  void resumePeriodicFrames() => _periodicPaused = false;

  Future<void> captureWithInstruction(String instruction) async {
    if (!_isWatching || _camera == null) return;

    final trimmed = instruction.trim();
    if (trimmed.isEmpty) return;

    pausePeriodicFrames();
    _queuedInstruction = trimmed;
    debugPrint('[WatchService] Queued instruction: $trimmed');

    if (_isAnalyzing) {
      cancelPendingAnalyses();
      return;
    }

    await _drainInstructionQueue();
  }

  Future<void> _drainInstructionQueue() async {
    while (_queuedInstruction != null && _isWatching && !_isAnalyzing) {
      _pendingInstruction = _queuedInstruction;
      _queuedInstruction = null;
      await captureFrame(forceInstruction: true);
    }
  }

  Future<void> captureFrame({bool forceInstruction = false}) async {
    if (!_isWatching || _camera == null) return;

    final userInstruction = forceInstruction ? _pendingInstruction : null;
    final hasInstruction =
        userInstruction != null && userInstruction.isNotEmpty;

    if (!hasInstruction) {
      if (_periodicPaused) return;
      if (_isAnalyzing) return;
      if (shouldSkipFrame?.call() ?? false) return;
      if (_mode == CompanionMode.liveTranslate) return;
    } else if (_isAnalyzing) {
      return;
    }

    _isAnalyzing = true;
    _frameCount++;
    final generation = _analysisGeneration;
    final frameNo = _frameCount;

    try {
      final file = await _camera!.takePicture();
      final bytes = await file.readAsBytes();

      if (generation != _analysisGeneration) {
        debugPrint('[WatchService] Frame $frameNo stale after capture — skip');
        if (hasInstruction && _queuedInstruction == null) {
          onInstructionStale?.call();
        }
        return;
      }

      final (systemInstruction, prompt) = _promptsForFrame(
        userInstruction: hasInstruction ? userInstruction : null,
      );

      if (hasInstruction) _pendingInstruction = null;

      debugPrint(
        '[WatchService] Analyzing frame $frameNo '
        '${hasInstruction ? "(instruction)" : "(proactive)"}...',
      );
      final text = await _analyzeFrame(
        imageBytes: bytes,
        prompt: prompt,
        systemInstruction: systemInstruction,
      );

      if (generation != _analysisGeneration) {
        debugPrint('[WatchService] Frame $frameNo stale after inference — skip');
        if (hasInstruction && _queuedInstruction == null) {
          onInstructionStale?.call();
        }
        return;
      }

      debugPrint('[WatchService] Frame $frameNo result: $text');

      if (!hasInstruction) {
        if (_recentNotes.contains(text)) return;
        _recentNotes.add(text);

        _contextBuffer.add(text);
        if (_contextBuffer.length > _maxContextFrames) {
          _contextBuffer.removeAt(0);
        }
      }

      _lastNote = text;
      if (_uiThrottle.shouldRun()) notifyListeners();

      if (hasInstruction) {
        onFrameResponse?.call(text, fromInstruction: true);
        return;
      }

      if (_mode == CompanionMode.liveTranslate) {
        if (_isActionable(text)) {
          onFrameResponse?.call(text, fromInstruction: false);
        }
        return;
      }

      if (_isActionable(text) && text != _lastAlerted) {
        _lastAlerted = text;
        onProactiveObservation?.call(text);
      }
    } catch (e, st) {
      debugPrint('[WatchService] Frame $frameNo error: $e\n$st');
      if (_isWatching && generation == _analysisGeneration) {
        _lastNote = 'Frame error';
        notifyListeners();
      }
    } finally {
      _isAnalyzing = false;
      if (_queuedInstruction != null) {
        unawaited(_drainInstructionQueue());
      }
    }
  }

  (String, String) _promptsForFrame({String? userInstruction}) {
    if (userInstruction != null) {
      return (
        frameInstructionSystemPrompt(),
        frameInstructionPrompt(userInstruction),
      );
    }

    if (_mode == CompanionMode.liveTranslate) {
      return (
        systemInstructionForMode(
          mode: _mode,
          sourceLanguage: _sourceLanguage,
          targetLanguage: _targetLanguage,
        ),
        translateFramePrompt(
          sourceLanguage: _sourceLanguage,
          targetLanguage: _targetLanguage,
        ),
      );
    }

    return (
      'Describe only what is NEW or ACTIONABLE. One sentence. '
      'If nothing notable, reply exactly: "nothing new".',
      'What is NEW or actionable in this frame?',
    );
  }

  bool _isActionable(String text) {
    final lower = text.toLowerCase();
    if (lower.isEmpty ||
        lower == 'nothing new' ||
        lower == 'nothing new.' ||
        lower.contains('no notable') ||
        lower.contains('same as before')) {
      return false;
    }
    return true;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
