enum CompanionMode {
  fieldCompanion('Field Companion', 'Say "Lilly" then your question'),
  liveTranslate('Live Translate', 'Speak source language, hear target');

  const CompanionMode(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

enum SessionPhase {
  idle,
  loading,
  connecting,
  connected,
  listening,
  awaitingInstruction,
  speaking,
  thinking,
  interrupted,
  proactive,
  error,
}

class TranscriptEntry {
  TranscriptEntry({
    required this.speaker,
    required this.text,
    required this.timestamp,
    this.isProactive = false,
    this.isPartial = false,
  });

  final String speaker;
  final String text;
  final DateTime timestamp;
  final bool isProactive;
  final bool isPartial;
}

const kWakeWordPattern = r'\b(lilly|lili|lily)\b';

const kSupportedLanguages = <String, String>{
  'en': 'English',
  'es': 'Spanish',
  'fr': 'French',
  'de': 'German',
  'ja': 'Japanese',
  'ko': 'Korean',
  'zh': 'Chinese',
  'hi': 'Hindi',
  'pt': 'Portuguese',
  'ar': 'Arabic',
};

String languageName(String code) =>
    kSupportedLanguages[code] ?? code;

String systemInstructionForMode({
  required CompanionMode mode,
  required String targetLanguage,
  required String sourceLanguage,
}) {
  switch (mode) {
    case CompanionMode.fieldCompanion:
      return '''
You are Lilly, a concise on-device field companion.
You see through the user's camera and hear their voice.
- Be brief: 1-2 sentences unless asked for more.
- When the user gives an instruction about a camera frame, answer ONLY that instruction.
- Describe only what is NEW, unusual, or actionable — warnings, signage, prices, hazards.
- If the user interrupts, stop and address their new question immediately.
''';
    case CompanionMode.liveTranslate:
      final source = languageName(sourceLanguage);
      final target = languageName(targetLanguage);
      return '''
You are a strict on-device translator. Source language: $source. Target language: $target.
RULES:
1. Output ONLY in $target. Never use $source in your reply.
2. Never add explanations, labels, or phrases like "translation:" or "it means".
3. Translate speech and visible text faithfully and naturally.
4. If input is already in $target, repeat it briefly in $target.
''';
  }
}

/// Wraps user speech for translate mode so Gemma returns target-language only.
String translateUserPrompt({
  required String text,
  required String sourceLanguage,
  required String targetLanguage,
}) {
  final source = languageName(sourceLanguage);
  final target = languageName(targetLanguage);
  return '''
Translate the following from $source to $target.
Reply with ONLY the $target translation — no other language, no commentary.

"$text"
''';
}

/// Wraps a camera-frame request for translate mode.
String translateFramePrompt({
  required String sourceLanguage,
  required String targetLanguage,
}) {
  final source = languageName(sourceLanguage);
  final target = languageName(targetLanguage);
  return '''
Read all visible text in this image (written in $source or any language).
Translate everything into $target.
Reply with ONLY the $target translation — no other language, no commentary.
''';
}

/// Wraps a camera-frame request when user gave an instruction via wake word.
String frameInstructionPrompt(String instruction) {
  return '''
The user INTERRUPTED you. Ignore any previous topic.

User instruction: "$instruction"

Look at this camera frame and answer ONLY the instruction above.
Do NOT give a generic scene description. Be concise — 1-2 sentences.
''';
}

String frameInstructionSystemPrompt() {
  return '''
You are Lilly, a concise on-device field companion.
The user interrupted you with a new instruction about the live camera frame.
Answer ONLY their instruction. Never give a generic scene tour.
''';
}
