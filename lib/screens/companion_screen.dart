import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/companion_models.dart';
import '../services/gemma_companion_service.dart';

class CompanionScreen extends StatefulWidget {
  const CompanionScreen({super.key});

  @override
  State<CompanionScreen> createState() => _CompanionScreenState();
}

class _CompanionScreenState extends State<CompanionScreen>
    with WidgetsBindingObserver {
  Timer? _loadingTimer;
  int _loadingSeconds = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<GemmaCompanionService>().initialize();
      _startLoadingTimer();
    });
  }

  void _startLoadingTimer() {
    _loadingTimer?.cancel();
    _loadingSeconds = 0;
    _loadingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final service = context.read<GemmaCompanionService>();
      if (service.modelReady) {
        _loadingTimer?.cancel();
        _loadingTimer = null;
      }
      if (mounted) setState(() => _loadingSeconds++);
    });
  }

  @override
  void dispose() {
    _loadingTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final service = context.read<GemmaCompanionService>();
    if (state == AppLifecycleState.paused && service.isLive) {
      service.stopLive();
    }
  }

  String _formatElapsed(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '${m}m ${s.toString().padLeft(2, '0')}s';
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<GemmaCompanionService>(
      builder: (context, service, _) {
        // Show loading screen until model is fully ready.
        if (!service.modelReady) {
          return Scaffold(
            backgroundColor: const Color(0xFF0D1117),
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Animated logo orb
                    Container(
                      width: 80,
                      height: 80,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: const Color(0xFF58A6FF).withValues(alpha: 0.15),
                        border: Border.all(color: const Color(0xFF58A6FF), width: 2),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF58A6FF).withValues(alpha: 0.3),
                            blurRadius: 24,
                            spreadRadius: 4,
                          ),
                        ],
                      ),
                      child: const CircularProgressIndicator(
                        color: Color(0xFF58A6FF),
                        strokeWidth: 2.5,
                      ),
                    ),
                    const SizedBox(height: 28),
                    const Text(
                      'Lilly',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'On-device AI Companion',
                      style: TextStyle(
                        color: Color(0xFF58A6FF),
                        fontSize: 13,
                        fontWeight: FontWeight.w400,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      service.statusMessage,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.75),
                        fontSize: 14,
                        height: 1.5,
                      ),
                    ),
                    // Progress bar for download
                    if (service.loadProgress > 0 && service.loadProgress < 100)
                      Padding(
                        padding: const EdgeInsets.only(top: 20),
                        child: Column(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: LinearProgressIndicator(
                                value: service.loadProgress / 100,
                                color: const Color(0xFF58A6FF),
                                backgroundColor: Colors.white12,
                                minHeight: 6,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${service.loadProgress}%',
                              style: const TextStyle(
                                color: Color(0xFF58A6FF),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    // Elapsed time counter — shows the app is alive
                    if (_loadingSeconds > 2)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.timer_outlined,
                                size: 14, color: Colors.white.withValues(alpha: 0.35)),
                            const SizedBox(width: 4),
                            Text(
                              _formatElapsed(_loadingSeconds),
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.35),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    // First-launch hint
                    if (_loadingSeconds > 10)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF238636).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: const Color(0xFF238636).withValues(alpha: 0.3),
                            ),
                          ),
                          child: const Text(
                            '⚡ First launch loads the AI engine into memory.\nThis takes 1–3 minutes. Subsequent launches are faster.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Color(0xFF3FB950),
                              fontSize: 12,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ),
                    if (service.storageNote != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        service.storageNote!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xFF3FB950),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }

        return Scaffold(
          backgroundColor: const Color(0xFF0D1117),
          body: SafeArea(
            child: Column(
              children: [
                _TopBar(service: service),
                Expanded(child: _MainStage(service: service)),
                _BottomControls(service: service),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.service});

  final GemmaCompanionService service;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          const Icon(Icons.memory, color: Color(0xFF58A6FF), size: 22),
          const SizedBox(width: 8),
          const Text(
            'Lilly',
            style: TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0xFF238636).withOpacity(0.2),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF238636).withOpacity(0.5)),
            ),
            child: const Text(
              'On-device',
              style: TextStyle(color: Color(0xFF3FB950), fontSize: 10),
            ),
          ),
          const Spacer(),
          if (service.isLive) _PhaseChip(phase: service.phase),
          IconButton(
            icon: const Icon(Icons.storage, color: Colors.white54, size: 20),
            tooltip: 'Clean duplicate models',
            onPressed: service.phase == SessionPhase.loading
                ? null
                : () => service.runStorageCleanup(),
          ),
        ],
      ),
    );
  }
}

class _PhaseChip extends StatelessWidget {
  const _PhaseChip({required this.phase});

  final SessionPhase phase;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (phase) {
      SessionPhase.listening => ('Listening', const Color(0xFF3FB950)),
      SessionPhase.awaitingInstruction => ('Say question', const Color(0xFFF0883E)),
      SessionPhase.speaking => ('Speaking', const Color(0xFF58A6FF)),
      SessionPhase.thinking => ('Thinking', Colors.white54),
      SessionPhase.interrupted => ('Interrupted', const Color(0xFFF0883E)),
      SessionPhase.proactive => ('Noticed', const Color(0xFFD2A8FF)),
      SessionPhase.error => ('Error', const Color(0xFFF85149)),
      _ => ('Live', const Color(0xFF58A6FF)),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.15),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: color, fontSize: 12)),
        ],
      ),
    );
  }
}

class _MainStage extends StatelessWidget {
  const _MainStage({required this.service});

  final GemmaCompanionService service;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (service.cameraReady && service.cameraEnabled)
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: CameraPreview(service.cameraController!),
            ),
          )
        else
          Center(
            child: Icon(
              Icons.videocam_off_outlined,
              size: 64,
              color: Colors.white.withOpacity(0.15),
            ),
          ),

        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withOpacity(0.3),
                  Colors.black.withOpacity(0.1),
                  Colors.black.withOpacity(0.85),
                ],
              ),
            ),
          ),
        ),

        if (service.proactiveAlert != null)
          Positioned(
            top: 12,
            left: 24,
            right: 24,
            child: _ProactiveBanner(
              message: service.proactiveAlert!,
              onDismiss: service.dismissProactiveAlert,
            ),
          ),

        if (service.showInterruptedBanner)
          const Positioned(
            top: 12,
            left: 24,
            right: 24,
            child: _InterruptedBanner(),
          ),

        Positioned(
          left: 0,
          right: 0,
          bottom: 120,
          child: Column(
            children: [
              _StatusOrb(
                phase: service.phase,
                userSpeaking: service.userSpeaking,
                modelSpeaking: service.modelSpeaking,
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  service.liveTranscript.isNotEmpty
                      ? service.liveTranscript
                      : service.statusMessage,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: service.liveTranscript.isNotEmpty
                        ? const Color(0xFF3FB950)
                        : Colors.white.withOpacity(0.85),
                    fontSize: 15,
                  ),
                ),
              ),
              if (service.isLive && service.cameraEnabled)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Camera: ${service.framesSent} frames analyzed',
                    style: TextStyle(
                      color: Colors.white.withOpacity(0.4),
                      fontSize: 11,
                    ),
                  ),
                ),
            ],
          ),
        ),

        // ── Tap-to-interrupt button ──────────────────────────────────────
        // Appears only when Lilly is speaking. Android's OS blocks the mic
        // during TTS, so a tap button is the reliable interrupt mechanism.
        if (service.modelSpeaking)
          Positioned(
            left: 0,
            right: 0,
            bottom: 200,
            child: Center(
              child: _InterruptButton(
                onTap: service.interruptSpeaking,
              ),
            ),
          ),

        Positioned(
          left: 12,
          right: 12,
          bottom: 8,
          child: _TranscriptPanel(entries: service.transcripts),
        ),
      ],
    );
  }
}

class _InterruptedBanner extends StatefulWidget {
  const _InterruptedBanner();

  @override
  State<_InterruptedBanner> createState() => _InterruptedBannerState();
}

class _InterruptedBannerState extends State<_InterruptedBanner>
    with SingleTickerProviderStateMixin {
  late AnimationController _anim;
  late Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    )..forward();
    _slide = Tween<Offset>(
      begin: const Offset(0, -0.5),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOut));
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SlideTransition(
      position: _slide,
      child: Material(
        color: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFF3D1F00),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFF0883E).withValues(alpha: 0.6)),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFF0883E).withValues(alpha: 0.25),
                blurRadius: 16,
                spreadRadius: 2,
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.pan_tool_alt, color: Color(0xFFF0883E), size: 18),
              const SizedBox(width: 8),
              const Text(
                'Interrupted — listening',
                style: TextStyle(
                  color: Color(0xFFF0883E),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Pulsing red button shown while Lilly is speaking.
/// Tap it to cut her off instantly.
class _InterruptButton extends StatefulWidget {
  const _InterruptButton({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_InterruptButton> createState() => _InterruptButtonState();
}

class _InterruptButtonState extends State<_InterruptButton>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, child) {
        final glow = 8.0 + _pulse.value * 16.0;
        return GestureDetector(
          onTap: widget.onTap,
          child: Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFFF85149).withValues(alpha: 0.15 + _pulse.value * 0.1),
              border: Border.all(
                color: const Color(0xFFF85149),
                width: 2.5,
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFFF85149).withValues(alpha: 0.5),
                  blurRadius: glow,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: const [
                Icon(Icons.stop_rounded, color: Color(0xFFF85149), size: 30),
                SizedBox(height: 2),
                Text(
                  'Tap to stop',
                  style: TextStyle(
                    color: Color(0xFFF85149),
                    fontSize: 9,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}


class _ProactiveBanner extends StatelessWidget {
  const _ProactiveBanner({required this.message, required this.onDismiss});

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF2D1B4E),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const Icon(Icons.visibility, color: Color(0xFFD2A8FF), size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Lilly noticed something',
                    style: TextStyle(
                      color: Color(0xFFD2A8FF),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    message,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close, color: Colors.white54, size: 18),
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusOrb extends StatefulWidget {
  const _StatusOrb({
    required this.phase,
    required this.userSpeaking,
    required this.modelSpeaking,
  });

  final SessionPhase phase;
  final bool userSpeaking;
  final bool modelSpeaking;

  @override
  State<_StatusOrb> createState() => _StatusOrbState();
}

class _StatusOrbState extends State<_StatusOrb>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = switch (widget.phase) {
      SessionPhase.listening => const Color(0xFF3FB950),
      SessionPhase.awaitingInstruction => const Color(0xFFF0883E),
      SessionPhase.speaking => const Color(0xFF58A6FF),
      SessionPhase.thinking => Colors.white54,
      SessionPhase.interrupted => const Color(0xFFF0883E),
      SessionPhase.proactive => const Color(0xFFD2A8FF),
      SessionPhase.error => const Color(0xFFF85149),
      _ => Colors.white38,
    };

    final isActive = widget.userSpeaking || widget.modelSpeaking;

    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, child) {
        final scale = isActive ? 1.0 + _pulse.value * 0.12 : 1.0;
        return Transform.scale(
          scale: scale,
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withOpacity(0.2),
              border: Border.all(color: color, width: 2),
              boxShadow: isActive
                  ? [
                      BoxShadow(
                        color: color.withOpacity(0.4),
                        blurRadius: 20,
                        spreadRadius: 4,
                      ),
                    ]
                  : null,
            ),
            child: Icon(
              switch (widget.phase) {
                SessionPhase.listening => Icons.mic,
                SessionPhase.awaitingInstruction => Icons.record_voice_over,
                SessionPhase.speaking => Icons.graphic_eq,
                SessionPhase.thinking => Icons.psychology,
                SessionPhase.interrupted => Icons.front_hand,
                SessionPhase.proactive => Icons.visibility,
                _ => Icons.sensors,
              },
              color: color,
              size: 32,
            ),
          ),
        );
      },
    );
  }
}

class _TranscriptPanel extends StatelessWidget {
  const _TranscriptPanel({required this.entries});

  final List<TranscriptEntry> entries;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();

    final recent =
        entries.length > 3 ? entries.sublist(entries.length - 3) : entries;

    return Container(
      constraints: const BoxConstraints(maxHeight: 110),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ListView.builder(
        reverse: true,
        shrinkWrap: true,
        itemCount: recent.length,
        itemBuilder: (context, i) {
          final entry = recent[recent.length - 1 - i];
          final isUser = entry.speaker == 'You';
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: RichText(
              text: TextSpan(
                children: [
                  TextSpan(
                    text: '${entry.speaker}: ',
                    style: TextStyle(
                      color: entry.isProactive
                          ? const Color(0xFFD2A8FF)
                          : isUser
                              ? const Color(0xFF3FB950)
                              : const Color(0xFF58A6FF),
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                  TextSpan(
                    text: entry.text,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _BottomControls extends StatelessWidget {
  const _BottomControls({required this.service});

  final GemmaCompanionService service;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      decoration: BoxDecoration(
        color: const Color(0xFF161B22),
        border: Border(top: BorderSide(color: Colors.white.withOpacity(0.08))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!service.isLive) ...[
            _ModeSelector(service: service),
            const SizedBox(height: 6),
            Text(
              service.mode.subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withOpacity(0.45),
                fontSize: 11,
              ),
            ),
            const SizedBox(height: 10),
            if (service.mode == CompanionMode.liveTranslate)
              _LanguageRow(service: service),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              if (!service.isLive && service.cameras.length > 1)
                IconButton(
                  onPressed: service.switchCamera,
                  icon: const Icon(Icons.cameraswitch, color: Colors.white54),
                ),
              Expanded(
                child: FilledButton.icon(
                  onPressed: !service.modelReady && !service.isLive
                      ? null
                      : () {
                          if (service.isLive) {
                            service.stopLive();
                          } else {
                            service.startLive();
                          }
                        },
                  style: FilledButton.styleFrom(
                    backgroundColor: service.isLive
                        ? const Color(0xFFF85149)
                        : const Color(0xFF238636),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  icon: Icon(service.isLive ? Icons.stop : Icons.sensors),
                  label: Text(
                    service.isLive ? 'End Session' : 'Go Live',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (!service.modelReady && service.phase != SessionPhase.loading)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                service.statusMessage,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withOpacity(0.5),
                  fontSize: 12,
                ),
              ),
            ),
          if (service.storageNote != null && service.modelReady)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                service.storageNote!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withOpacity(0.4),
                  fontSize: 11,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ModeSelector extends StatelessWidget {
  const _ModeSelector({required this.service});

  final GemmaCompanionService service;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: CompanionMode.values.map((mode) {
        final selected = service.mode == mode;
        return Expanded(
          child: Padding(
            padding: EdgeInsets.only(
              right: mode == CompanionMode.fieldCompanion ? 6 : 0,
              left: mode == CompanionMode.liveTranslate ? 6 : 0,
            ),
            child: GestureDetector(
              onTap: () => service.setMode(mode),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                decoration: BoxDecoration(
                  color: selected ? const Color(0xFF21262D) : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: selected
                        ? const Color(0xFF58A6FF)
                        : Colors.white.withOpacity(0.15),
                  ),
                ),
                child: Column(
                  children: [
                    Icon(
                      mode == CompanionMode.fieldCompanion
                          ? Icons.explore_outlined
                          : Icons.translate,
                      color: selected ? const Color(0xFF58A6FF) : Colors.white54,
                      size: 20,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      mode.label,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: selected ? Colors.white : Colors.white54,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

class _LanguageRow extends StatelessWidget {
  const _LanguageRow({required this.service});

  final GemmaCompanionService service;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _LangDropdown(
            label: 'From',
            value: service.sourceLanguage,
            onChanged: service.setSourceLanguage,
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 8),
          child: Icon(Icons.arrow_forward, color: Colors.white38, size: 18),
        ),
        Expanded(
          child: _LangDropdown(
            label: 'To',
            value: service.targetLanguage,
            onChanged: service.setTargetLanguage,
          ),
        ),
      ],
    );
  }
}

class _LangDropdown extends StatelessWidget {
  const _LangDropdown({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(color: Colors.white.withOpacity(0.5), fontSize: 11),
        ),
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.white.withOpacity(0.15)),
            borderRadius: BorderRadius.circular(8),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: value,
              isExpanded: true,
              dropdownColor: const Color(0xFF21262D),
              style: const TextStyle(color: Colors.white, fontSize: 13),
              items: kSupportedLanguages.entries
                  .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                  .toList(),
              onChanged: (v) {
                if (v != null) onChanged(v);
              },
            ),
          ),
        ),
      ],
    );
  }
}
