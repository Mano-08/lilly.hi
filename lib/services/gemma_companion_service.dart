import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_gemma/flutter_gemma.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_recognition_result.dart' as stt show SpeechRecognitionResult;
import 'package:speech_to_text/speech_to_text.dart' as stt;

import '../models/companion_models.dart';
import '../watch_service.dart';
import 'model_storage_service.dart';
import 'performance_utils.dart';

/// On-device companion optimized for mobile: cached model, serialized inference,
/// lazy camera, and wake-word driven vision.
class GemmaCompanionService extends ChangeNotifier {
  GemmaCompanionService();

  final stt.SpeechToText _speech = stt.SpeechToText();
  final FlutterTts _tts = FlutterTts();
  final InferenceQueue _inferenceQueue = InferenceQueue();
  final RegExp _wakeWord = RegExp(kWakeWordPattern, caseSensitive: false);
  final _uiThrottle = Throttle(const Duration(milliseconds: 400));

  dynamic _model;
  WatchService? _watchService;
  CameraController? _cameraController;
  DateTime? _modelLoadStartTime;
  bool _isStartingListen = false;      // prevents concurrent listen() calls
  Timer? _listenRestartTimer;          // debounces restarts to avoid error_busy
  DateTime? _lastListenAttempt;        // tracks last listen start time

  CompanionMode _mode = CompanionMode.fieldCompanion;
  // Start as loading so the very first frame shows the loading screen.
  SessionPhase _phase = SessionPhase.loading;
  String _sourceLanguage = 'en';
  String _targetLanguage = 'es';
  String _statusMessage = 'Initializing...';
  String? _proactiveAlert;
  String? _storageNote;
  String _liveTranscript = '';
  int _loadProgress = 0;
  bool _modelReady = false;
  bool _isLive = false;
  bool _userSpeaking = false;
  bool _modelSpeaking = false;
  bool _isListening = false;
  bool _awaitingInstruction = false;
  bool _instructionInFlight = false;
  bool _showInterruptedBanner = false;
  int _framesSent = 0;
  int _generationEpoch = 0;
  Timer? _interruptedBannerTimer;

  final List<TranscriptEntry> _transcripts = [];
  final List<CameraDescription> _cameras = [];
  int _cameraIndex = 0;

  bool get modelReady => _modelReady;
  CompanionMode get mode => _mode;
  SessionPhase get phase => _phase;
  String get sourceLanguage => _sourceLanguage;
  String get targetLanguage => _targetLanguage;
  String get statusMessage => _statusMessage;
  String? get proactiveAlert => _proactiveAlert;
  String? get storageNote => _storageNote;
  int get loadProgress => _loadProgress;
  Duration get modelLoadElapsed =>
      _modelLoadStartTime != null ? DateTime.now().difference(_modelLoadStartTime!) : Duration.zero;
  String get liveTranscript => _liveTranscript;
  bool get isLive => _isLive;
  bool get awaitingInstruction => _awaitingInstruction;
  bool get showInterruptedBanner => _showInterruptedBanner;
  bool get userSpeaking => _userSpeaking;
  bool get modelSpeaking => _modelSpeaking;
  int get framesSent => _framesSent;
  CameraController? get cameraController => _cameraController;
  bool get cameraReady => _cameraController?.value.isInitialized ?? false;
  bool get cameraEnabled => _isLive;
  List<TranscriptEntry> get transcripts => List.unmodifiable(_transcripts);
  List<CameraDescription> get cameras => List.unmodifiable(_cameras);

  Future<void> initialize() async {
    await _requestPermissions();
    await _initSpeech();
    await _initTts();

    try {
      _cameras
        ..clear()
        ..addAll(await availableCameras());
    } catch (e) {
      debugPrint('Camera unavailable: $e');
    }

    unawaited(_loadModel());
    notifyListeners();
  }

  Future<void> _requestPermissions() async {
    await [Permission.microphone, Permission.camera].request();
  }

  String _lastPartialTranscript = '';
bool _partialConsumed = true; // true = nothing pending to salvage
int _busyRetryCount = 0;
static const _baseRestartDelay = Duration(milliseconds: 700);
static const _maxRestartDelay = Duration(milliseconds: 4000);

Duration _nextRestartDelay() {
  final ms = _baseRestartDelay.inMilliseconds * (1 << _busyRetryCount.clamp(0, 3));
  return Duration(milliseconds: ms.clamp(_baseRestartDelay.inMilliseconds, _maxRestartDelay.inMilliseconds));
}

Future<void> _initSpeech() async {
  final available = await _speech.initialize(
    onStatus: (status) {
      debugPrint('[Speech] status: $status');

      if (status == 'listening') {
        _busyRetryCount = 0;
        if (_phase != SessionPhase.awaitingInstruction) {
          _phase = SessionPhase.listening;
          _notifyThrottled();
        }
        return;
      }

      // Session ended (either 'notListening' or the terminal 'done').
      // On some OEM builds this happens with NO error and NO final result —
      // salvage whatever partial transcript we had, so speech isn't lost.
      if (status == 'done') {
        _trySalvagePartial(reason: 'status:done');
      }

      if ((status == 'notListening' || status == 'done') && _isLive && !_modelSpeaking) {
        _scheduleListenRestart(_nextRestartDelay());
      }
    },
    onError: (error) {
      debugPrint('[Speech] error: ${error.errorMsg} (permanent: ${error.permanent})');
      if (!_isLive || _modelSpeaking) return;

      if (error.errorMsg.contains('no_match')) {
        _trySalvagePartial(reason: 'error:no_match');
      }
      if (error.errorMsg.contains('busy')) _busyRetryCount++;

      _scheduleListenRestart(_nextRestartDelay());
    },
  );
  debugPrint('[Speech] available: $available');
}

/// Called from onStatus('done') or onError('no_match'). Both paths can fire
/// for the same session — _partialConsumed prevents double-processing.
void _trySalvagePartial({required String reason}) {
  if (_partialConsumed) return;
  final salvaged = _lastPartialTranscript.trim();
  if (salvaged.isEmpty) return;

  _partialConsumed = true;
  _lastPartialTranscript = '';
  _liveTranscript = '';
  _userSpeaking = false;

  debugPrint('🎤 [Speech] SALVAGED via $reason → "$salvaged"');
  notifyListeners();

  if (_mode == CompanionMode.liveTranslate) {
    unawaited(_handleTranslateSpeech(salvaged));
  } else {
    unawaited(_handleFieldCompanionSpeech(salvaged));
  }
}

  /// Schedule a single debounced listen restart. Cancels any pending restart.
  void _scheduleListenRestart(Duration delay) {
    _listenRestartTimer?.cancel();
    _listenRestartTimer = Timer(delay, () => unawaited(_ensureListening()));
  }

  static const _restartDelayAfterSpeaking = Duration(milliseconds: 500);

Future<void> _initTts() async {
  await _tts.setSpeechRate(0.48);
  await _tts.setVolume(1.0);
  _tts.setStartHandler(() {
    _modelSpeaking = true;
    _phase = SessionPhase.speaking;
    _notifyThrottled();
  });
  _tts.setCompletionHandler(() {
    _modelSpeaking = false;
    if (_isLive && _phase == SessionPhase.speaking) _setReadyStatus();
    _notifyThrottled();
    _scheduleListenRestart(_restartDelayAfterSpeaking); // was: unawaited(_ensureListening())
  });
  _tts.setCancelHandler(() {
    _modelSpeaking = false;
    _notifyThrottled();
    _scheduleListenRestart(_restartDelayAfterSpeaking); // was: unawaited(_ensureListening())
  });
}

  void _setReadyStatus() {
    _phase = _awaitingInstruction
        ? SessionPhase.awaitingInstruction
        : SessionPhase.connected;
    _statusMessage = switch (_mode) {
      CompanionMode.liveTranslate =>
        'Listening in ${languageName(_sourceLanguage)} → ${languageName(_targetLanguage)}',
      CompanionMode.fieldCompanion when _awaitingInstruction =>
        'Say your question...',
      CompanionMode.fieldCompanion => 'Say "Lilly" then your question',
    };
  }

  void _notifyThrottled() {
    if (_uiThrottle.shouldRun()) notifyListeners();
  }

  Future<void> _loadModel() async {
    _phase = SessionPhase.loading;
    _loadProgress = 0;
    _statusMessage = 'Checking for cached model...';
    _modelLoadStartTime = DateTime.now();
    notifyListeners();

    try {
      final storage = await ModelStorageService.ensureModelInstalled(
        onProgress: (p) {
          _loadProgress = p;
          _statusMessage = p < 100
              ? 'Downloading model... $p%'
              : 'Preparing model files...';
          notifyListeners();
        },
      );

      if (storage.freedBytes > 0) {
        _storageNote =
            'Freed ${storage.freedMb} MB (${storage.duplicatesRemoved + storage.orphansRemoved} duplicates removed)';
      }

      _statusMessage = 'Loading AI engine into memory...';
      notifyListeners();

      // Let the loading UI paint before the heavy native engine init.
      await Future<void>.delayed(const Duration(milliseconds: 100));

      _model = await _loadActiveModel();

      _watchService = WatchService(
        analyzeFrame: _analyzeFrame,
        camera: _cameraController,
        onProactiveObservation: _onProactiveObservation,
        onFrameResponse: (response, {required fromInstruction}) {
          unawaited(_onFrameResponse(response, fromInstruction: fromInstruction));
        },
        onInstructionStale: _onInstructionStale,
        shouldSkipFrame: _shouldSkipWatchFrame,
        // 8s gives the model time to finish inference before the next frame
        // fires. At 5s, frames piled up in the InferenceQueue causing cascading
        // latency. Gemma 4 vision on mobile takes ~3-6s per frame.
        frameInterval: const Duration(seconds: 8),
      );

      _modelReady = true;
      _phase = SessionPhase.idle;
      _statusMessage = 'Model ready — tap Go Live';
      notifyListeners();
    } catch (e, st) {
      debugPrint('[Gemma] Model load failed: $e\n$st');
      _phase = SessionPhase.error;
      _statusMessage = 'Model load failed: $e';
      notifyListeners();
    }
  }

  Future<dynamic> _loadActiveModel() async {
    try {
      return await FlutterGemma.getActiveModel(
        maxTokens: 1024,
        preferredBackend: PreferredBackend.gpu,
        supportImage: true,
      );
    } catch (e) {
      debugPrint('[Gemma] GPU load failed, trying CPU: $e');
      return FlutterGemma.getActiveModel(
        maxTokens: 1024,
        preferredBackend: PreferredBackend.cpu,
        supportImage: true,
      );
    }
  }

  /// Ephemeral chat per inference — avoids session conflicts on mobile.
  Future<String> _analyzeFrame({
    required Uint8List imageBytes,
    required String prompt,
    required String systemInstruction,
  }) {
    return _inferenceQueue.run(() async {
      dynamic chat;
      try {
        chat = await _model.createChat(
          supportImage: true,
          systemInstruction: systemInstruction,
          // 48 tokens is enough for a one-sentence proactive observation.
          // Using 128 made the model run far longer than needed for short answers.
          maxOutputTokens: 48,
        );
        await chat.addQueryChunk(Message.withImages(
          text: prompt,
          imageBytes: [imageBytes],
          isUser: true,
        ));
        final response = await chat.generateChatResponse();
        return _extractText(response).trim();
      } finally {
        await chat?.close();
      }
    });
  }

  Future<String> _runTextInference({
    required String prompt,
    required String systemInstruction,
    bool withImage = false,
    Uint8List? imageBytes,
  }) {
    return _inferenceQueue.run(() async {
      dynamic chat;
      try {
        chat = await _model.createChat(
          supportImage: withImage,
          systemInstruction: systemInstruction,
          maxOutputTokens: 128,
        );
        if (withImage && imageBytes != null) {
          await chat.addQueryChunk(Message.withImages(
            text: prompt,
            imageBytes: [imageBytes],
            isUser: true,
          ));
        } else {
          await chat.addQueryChunk(Message.text(text: prompt, isUser: true));
        }
        final response = await chat.generateChatResponse();
        return _extractText(response).trim();
      } finally {
        await chat?.close();
      }
    });
  }

  bool _shouldSkipWatchFrame() {
    return _modelSpeaking ||
        _awaitingInstruction ||
        _instructionInFlight ||
        _phase == SessionPhase.thinking ||
        _phase == SessionPhase.interrupted ||
        _inferenceQueue.isBusy;
  }

  void setMode(CompanionMode mode) {
    if (_isLive) return;
    _mode = mode;
    notifyListeners();
  }

  void setSourceLanguage(String code) {
    if (_isLive) return;
    _sourceLanguage = code;
    notifyListeners();
  }

  void setTargetLanguage(String code) {
    if (_isLive) return;
    _targetLanguage = code;
    notifyListeners();
  }

  Future<void> switchCamera() async {
    if (_cameras.length < 2 || _isLive) return;
    _cameraIndex = (_cameraIndex + 1) % _cameras.length;
    await _initCamera(_cameras[_cameraIndex]);
    _watchService?.updateCamera(_cameraController);
    notifyListeners();
  }

  Future<void> startLive() async {
    if (!_modelReady || _isLive) return;

    _phase = SessionPhase.connecting;
    _statusMessage = 'Starting live session...';
    _transcripts.clear();
    _proactiveAlert = null;
    _awaitingInstruction = false;
    notifyListeners();

    try {
      if (_cameras.isNotEmpty) {
        await _initCamera(_cameras[_cameraIndex]);
      }

      _watchService?.configure(
        mode: _mode,
        sourceLanguage: _sourceLanguage,
        targetLanguage: _targetLanguage,
      );

      if (cameraReady) {
        final started = await _watchService?.startWatching() ?? false;
        if (started) {
          _framesSent = 0;
          _watchService!.addListener(_onWatchUpdate);
        }
      }

      await _startContinuousListening();

      _isLive = true;
      _setReadyStatus();
      notifyListeners();
    } catch (e, st) {
      debugPrint('[Gemma] startLive failed: $e\n$st');
      _phase = SessionPhase.error;
      _statusMessage = 'Failed to start: $e';
      notifyListeners();
    }
  }

  void _onWatchUpdate() {
    _framesSent = _watchService?.frameCount ?? 0;
    _notifyThrottled();
  }

  Future<void> stopLive() async {
    if (!_isLive) return;

    _watchService?.removeListener(_onWatchUpdate);
    await _watchService?.stopWatching();
    await _speech.stop();
    await _tts.stop();
    _listenRestartTimer?.cancel();
    _listenRestartTimer = null;
    _isStartingListen = false;
    _isListening = false;
    _awaitingInstruction = false;
    _instructionInFlight = false;
    _showInterruptedBanner = false;
    _interruptedBannerTimer?.cancel();
    _generationEpoch++;
    _inferenceQueue.reset();

    await _cameraController?.dispose();
    _cameraController = null;
    _watchService?.updateCamera(null);

    _isLive = false;
    _userSpeaking = false;
    _modelSpeaking = false;
    _liveTranscript = '';
    _phase = SessionPhase.idle;
    _statusMessage = 'Session ended';
    notifyListeners();
  }

  Future<void> _ensureListening() async {
    if (!_isLive || _modelSpeaking) return;
    // Prevent concurrent listen() calls — a leading guard.
    if (_isStartingListen) return;
    // Debounce: don't restart within 700ms of the last attempt.
    // This catches cases where onStatus fires multiple times rapidly.
    final now = DateTime.now();
    if (_lastListenAttempt != null &&
        now.difference(_lastListenAttempt!) < const Duration(milliseconds: 700)) {
      return;
    }
    try {
      if (!_speech.isListening) {
        _isStartingListen = true;
        _lastListenAttempt = DateTime.now();
        debugPrint('[Speech] Restarting listener...');
        await _startContinuousListening();
      }
    } catch (e) {
      debugPrint('[Speech] Restart failed: $e');
    } finally {
      _isStartingListen = false;
    }
  }
  

  Future<void> _startContinuousListening() async {
    if (!_speech.isAvailable) {
      debugPrint('[Speech] Not available on this device');
      return;
    }
    _lastPartialTranscript = '';
_partialConsumed = true;

    final locale = _localeForLanguage(_sourceLanguage);
    final locales = await _speech.locales();
    final hasLocale = locales.any((l) => l.localeId == locale);
    final localeId = hasLocale ? locale : 'en_US';
    debugPrint('[Speech] Listening with locale: $localeId');

    _isListening = true;
    if (_phase != SessionPhase.awaitingInstruction) {
      _phase = SessionPhase.listening;
    }
    notifyListeners();

    await _speech.listen(
      onResult: _onSpeechResult,
      listenFor: const Duration(hours: 8),
      pauseFor: const Duration(seconds: 5),
      partialResults: true,
      localeId: localeId,
      cancelOnError: false,
      listenMode: stt.ListenMode.dictation,
    );
  }


void _onSpeechResult(stt.SpeechRecognitionResult result) {
  final words = result.recognizedWords;
  _liveTranscript = words;
  _userSpeaking = !result.finalResult;

  if (words.trim().isNotEmpty) {
    _lastPartialTranscript = words.trim();
    _partialConsumed = false; // there's now something worth salvaging if the session dies
    debugPrint('🎤 [Speech] Partial: "$words"');
  }

  if (_mode == CompanionMode.fieldCompanion &&
      !_awaitingInstruction &&
      _wakeWord.hasMatch(words)) {
    debugPrint('👂 [Speech] Wake word detected in: "$words"');
    unawaited(_interruptModel(showBanner: true));
    _awaitingInstruction = true;
    _phase = SessionPhase.awaitingInstruction;
    _statusMessage = 'Listening for your question...';
  }

  if (!result.finalResult) {
    notifyListeners();
    return;
  }

  debugPrint('✅ [Speech] FINAL: "$words"');
  _liveTranscript = '';
  _userSpeaking = false;
  _partialConsumed = true; // consumed via the normal path below
  _lastPartialTranscript = '';
  notifyListeners();

  if (words.trim().isEmpty) return;

  if (_mode == CompanionMode.liveTranslate) {
    unawaited(_handleTranslateSpeech(words.trim()));
  } else {
    unawaited(_handleFieldCompanionSpeech(words.trim()));
  }
}
  Future<void> _handleFieldCompanionSpeech(String text) async {
    if (!_isLive) return;
    try {
    String? instruction;

    if (_awaitingInstruction) {
      instruction = _extractInstruction(text);
      if (instruction == null || instruction.isEmpty) {
        if (_wakeWord.hasMatch(text.trim())) {
          _awaitingInstruction = true;
          _phase = SessionPhase.awaitingInstruction;
          _statusMessage = 'What do you need?';
          notifyListeners();
          return;
        }
        instruction = text.trim();
        debugPrint('🧭 [Instruction] Extracted: "$instruction"');
      }
      _awaitingInstruction = false;
      if (instruction.isEmpty) {
        _awaitingInstruction = true;
        _phase = SessionPhase.awaitingInstruction;
        _statusMessage = 'What do you need?';
        notifyListeners();
        return;
      }
    } else if (_wakeWord.hasMatch(text)) {
      await _interruptModel(showBanner: true);
      instruction = _extractInstruction(text);
      if (instruction == null || instruction.isEmpty) {
        _awaitingInstruction = true;
        _phase = SessionPhase.awaitingInstruction;
        _statusMessage = 'What do you need?';
        notifyListeners();
        return;
      }
    } else {
      _setReadyStatus();
      notifyListeners();
      return;
    }

    if (instruction.isEmpty) return;

    if (!cameraReady) {
      _statusMessage = 'Camera not ready — cannot analyze frame';
      notifyListeners();
      return;
    }

    await _interruptModel(showBanner: false);
    if (!_isLive) return;

    _instructionInFlight = true;
    _appendTranscript('You', instruction);
    _phase = SessionPhase.thinking;
    _statusMessage = 'Answering your question...';
    notifyListeners();

    try {
      await _watchService?.captureWithInstruction(instruction);
    } catch (e) {
      debugPrint('[Gemma] Instruction capture failed: $e');
      _instructionInFlight = false;
      _watchService?.resumePeriodicFrames();
      _phase = SessionPhase.error;
      _statusMessage = 'Vision error: $e';
      notifyListeners();
      unawaited(_ensureListening());
    }
  }
  catch (e, st) {
  debugPrint('❌ [Gemma] Field companion handling failed: $e\n$st');
    _awaitingInstruction = false;
    _instructionInFlight = false;
    _watchService?.resumePeriodicFrames();
    _setReadyStatus();
    notifyListeners();
    unawaited(_ensureListening());
    }
  }

  Future<void> _handleTranslateSpeech(String text) async {
    if (!_isLive) return;

    if (_modelSpeaking) await _interruptModel();

    _appendTranscript('You', text);
    _phase = SessionPhase.thinking;
    _statusMessage =
        'Translating ${languageName(_sourceLanguage)} → ${languageName(_targetLanguage)}...';
    notifyListeners();

    final epoch = _generationEpoch;
    try {
      final translation = await _runTextInference(
        prompt: translateUserPrompt(
          text: text,
          sourceLanguage: _sourceLanguage,
          targetLanguage: _targetLanguage,
        ),
        systemInstruction: systemInstructionForMode(
          mode: CompanionMode.liveTranslate,
          sourceLanguage: _sourceLanguage,
          targetLanguage: _targetLanguage,
        ),
      );

      if (epoch != _generationEpoch || !_isLive) return;

      if (translation.isEmpty) {
        _statusMessage = 'No translation returned — try again';
        _setReadyStatus();
        notifyListeners();
        unawaited(_ensureListening());
        return;
      }

      _appendTranscript(languageName(_targetLanguage), translation);
      _phase = SessionPhase.speaking;
      notifyListeners();
      await _speak(translation);

      if (_isLive && epoch == _generationEpoch) {
        _setReadyStatus();
        notifyListeners();
      }
    } catch (e, st) {
      debugPrint('[Gemma] Translation failed: $e\n$st');
      if (epoch != _generationEpoch) return;
      _phase = SessionPhase.error;
      _statusMessage = 'Translation error: $e';
      notifyListeners();
      unawaited(_ensureListening());
    }
  }

  Future<void> _onFrameResponse(String response, {required bool fromInstruction}) async {
    if (!_isLive || response.isEmpty) return;

    final epoch = _generationEpoch;

    if (fromInstruction) {
      if (epoch != _generationEpoch) return;

      _instructionInFlight = false;
      _watchService?.resumePeriodicFrames();
      _appendTranscript('Lilly', response);
      _phase = SessionPhase.speaking;
      notifyListeners();
      await _speak(response);
      if (_isLive && epoch == _generationEpoch) {
        _setReadyStatus();
        notifyListeners();
      }
      return;
    }

    if (epoch != _generationEpoch) return;
    if (_instructionInFlight || _awaitingInstruction) return;

    if (_mode == CompanionMode.liveTranslate) {
      if (_userSpeaking || _modelSpeaking) return;
      _appendTranscript(languageName(_targetLanguage), response);
      _phase = SessionPhase.speaking;
      notifyListeners();
      await _speak(response);
      if (_isLive && epoch == _generationEpoch) {
        _setReadyStatus();
        notifyListeners();
      }
    }
  }

  Future<void> _interruptModel({bool showBanner = true}) async {
    _generationEpoch++;
    _instructionInFlight = false;
    _watchService?.cancelPendingAnalyses();
    _watchService?.pausePeriodicFrames();
    await _tts.stop();
    _modelSpeaking = false;
    _proactiveAlert = null;
    _phase = SessionPhase.interrupted;
    _statusMessage = 'Interrupted — listening';

    if (showBanner) {
      _showInterruptedBanner = true;
      _interruptedBannerTimer?.cancel();
      _interruptedBannerTimer = Timer(const Duration(seconds: 2), () {
        _showInterruptedBanner = false;
        if (_isLive && _phase == SessionPhase.interrupted) {
          _setReadyStatus();
        }
        notifyListeners();
      });
    }

    notifyListeners();
    debugPrint('[Gemma] Interrupted (epoch=$_generationEpoch)');
  }

  void _onInstructionStale() {
    if (!_instructionInFlight || !_isLive) return;
    _instructionInFlight = false;
    _watchService?.resumePeriodicFrames();
    _setReadyStatus();
    notifyListeners();
    debugPrint('[Gemma] Instruction analysis was superseded');
  }

  void _onProactiveObservation(String observation) {
    if (!_isLive || _instructionInFlight || _awaitingInstruction) return;
    if (_modelSpeaking || _inferenceQueue.isBusy) return;

    final epoch = _generationEpoch;

    _proactiveAlert = observation;
    _phase = SessionPhase.proactive;
    _appendTranscript('Lilly', observation, isProactive: true);
    notifyListeners();

    unawaited(() async {
      if (epoch != _generationEpoch || !_isLive) return;
      await _speak(observation);
      if (epoch != _generationEpoch || !_isLive) return;
      _setReadyStatus();
      notifyListeners();
    }());
  }

  Future<void> _speak(String text) async {
    if (text.trim().isEmpty) return;
    final locale = _mode == CompanionMode.liveTranslate
        ? _localeForLanguage(_targetLanguage)
        : _localeForLanguage('en');
    await _tts.setLanguage(locale);
    await _tts.speak(text);
  }

  String? _extractInstruction(String text) {
    final match = _wakeWord.firstMatch(text);
    if (match == null) return null;
    final after = text.substring(match.end).trim();
    return after.replaceFirst(RegExp(r'^[,:\s]+'), '').trim();
  }

  void dismissProactiveAlert() {
    _proactiveAlert = null;
    if (_isLive) _setReadyStatus();
    notifyListeners();
  }

  /// Called by the UI tap-to-interrupt button.
  /// Stops TTS immediately and resumes listening.
  Future<void> interruptSpeaking() async {
    if (!_isLive) return;
    debugPrint('[Gemma] Manual interrupt triggered');
    await _tts.stop();
    await _interruptModel(showBanner: true);
    await _ensureListening();
  }


  Future<void> runStorageCleanup() async {
    _statusMessage = 'Cleaning duplicate models...';
    notifyListeners();

    final result = await ModelStorageService.cleanupStorage();
    _storageNote = result.freedBytes > 0
        ? 'Freed ${result.freedMb} MB'
        : 'No duplicate models found';
    _statusMessage = _modelReady ? 'Model ready — tap Go Live' : _statusMessage;
    notifyListeners();
  }

  void _appendTranscript(String speaker, String text, {bool isProactive = false}) {
    if (text.trim().isEmpty) return;
    _transcripts.add(TranscriptEntry(
      speaker: speaker,
      text: text.trim(),
      timestamp: DateTime.now(),
      isProactive: isProactive,
    ));
    if (_transcripts.length > 50) _transcripts.removeAt(0);
  }

  String _extractText(dynamic response) {
    if (response is TextResponse) return response.token;
    if (response is ThinkingResponse) return response.content;
    if (response is FunctionCallResponse) return '[function: ${response.name}]';
    return response.toString();
  }

  String _localeForLanguage(String code) {
    return switch (code) {
      'es' => 'es_ES',
      'fr' => 'fr_FR',
      'de' => 'de_DE',
      'ja' => 'ja_JP',
      'ko' => 'ko_KR',
      'zh' => 'zh_CN',
      'hi' => 'hi_IN',
      'pt' => 'pt_BR',
      'ar' => 'ar_SA',
      _ => 'en_US',
    };
  }

  Future<void> _initCamera(CameraDescription description) async {
    await _cameraController?.dispose();
    final controller = CameraController(
      description,
      ResolutionPreset.low,
      enableAudio: false,
    );
    try {
      await controller.initialize();
      _cameraController = controller;
      _watchService?.updateCamera(controller);
    } catch (e) {
      debugPrint('Camera init failed: $e');
      _cameraController = null;
    }
  }

  @override
  void dispose() {
    _interruptedBannerTimer?.cancel();
    _listenRestartTimer?.cancel();
    _watchService?.removeListener(_onWatchUpdate);
    _watchService?.dispose();
    unawaited(_speech.stop());
    unawaited(_tts.stop());
    unawaited(_cameraController?.dispose());
    unawaited(_model?.close());
    super.dispose();
  }
}
