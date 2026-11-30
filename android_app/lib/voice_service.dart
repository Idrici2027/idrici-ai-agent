import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// A language the user can talk in.
class VoiceLanguage {
  const VoiceLanguage(this.label, this.sttLocale, this.ttsLocale);

  final String label;

  /// Locale used for speech recognition (e.g. ar_DZ).
  final String sttLocale;

  /// Locale used for the spoken reply (e.g. ar-SA).
  final String ttsLocale;

  bool get isArabic => ttsLocale.startsWith('ar');
}

const List<VoiceLanguage> voiceLanguages = [
  VoiceLanguage('العربية', 'ar_DZ', 'ar-SA'),
  VoiceLanguage('Français', 'fr_FR', 'fr-FR'),
  VoiceLanguage('English', 'en_US', 'en-US'),
];

typedef SpeechTextCallback = void Function(String text, bool isFinal);

/// Speech recognition (speech to text) and spoken replies (text to speech).
class VoiceService {
  static const int _maxSpokenChars = 3500;

  final SpeechToText _stt = SpeechToText();
  final FlutterTts _tts = FlutterTts();

  bool _sttReady = false;
  List<LocaleName>? _locales;

  // Listening-session guard. Some recognizers (seen on Android 13) can stay
  // in "listening" forever without delivering a result, a status or an error.
  // These limits only end a session that is truly silent/stuck; a normal
  // session is ended by the recognizer itself well before they fire.
  static const Duration _hardLimit = Duration(seconds: 45); // > listenFor
  static const Duration _idleLimit = Duration(seconds: 12);
  static const Duration _stopGrace = Duration(seconds: 3);
  static const Duration _localesLimit = Duration(seconds: 4);
  static const double _speechLevel = 0.3;

  Timer? _hardTimer;
  Timer? _idleTimer;
  Timer? _stopTimer;
  void Function()? _onSessionTimeout;

  bool get isListening => _stt.isListening;

  /// Prepares speech recognition (asks for the microphone permission the
  /// first time). Returns false if recognition is not available.
  Future<bool> initSpeech({
    required void Function(String status) onStatus,
    required void Function(String error) onError,
  }) async {
    if (_sttReady) return true;

    try {
      _sttReady = await _stt.initialize(
        onStatus: (status) {
          if (status == 'done') _clearWatch();
          onStatus(status);
        },
        onError: (error) {
          _clearWatch();
          onError(error.errorMsg);
        },
      );
    } catch (_) {
      _sttReady = false;
    }
    return _sttReady;
  }

  Future<String?> _resolveLocale(String wanted) async {
    if (_locales == null || _locales!.isEmpty) {
      try {
        _locales = await _stt.locales().timeout(_localesLimit);
      } catch (_) {
        _locales = null;
        return null; // let the device pick its default
      }
    }
    final locales = _locales!;

    String norm(String id) => id.replaceAll('-', '_').toLowerCase();
    final target = norm(wanted);

    for (final locale in locales) {
      if (norm(locale.localeId) == target) return locale.localeId;
    }

    // Same language, other country (e.g. ar_DZ not installed -> ar_SA).
    final language = target.split('_').first;
    for (final locale in locales) {
      if (norm(locale.localeId).startsWith('${language}_')) {
        return locale.localeId;
      }
    }

    return null; // let the device pick its default
  }

  /// Starts listening. [onText] receives partial results while the user is
  /// talking and a final one at the end. [onLevel] receives 0..1 loudness.
  Future<void> listen({
    required VoiceLanguage language,
    required SpeechTextCallback onText,
    void Function(double level)? onLevel,
    void Function()? onSessionTimeout,
  }) async {
    // Armed first, so that even a stuck locale lookup or start is covered.
    _armWatch(onSessionTimeout);

    final locale = await _resolveLocale(language.sttLocale);

    await _stt.listen(
      onResult: (SpeechRecognitionResult result) {
        if (result.finalResult) {
          _clearWatch();
        } else if (result.recognizedWords.isNotEmpty) {
          _touch();
        }
        onText(result.recognizedWords, result.finalResult);
      },
      localeId: locale,
      listenFor: const Duration(seconds: 40),
      pauseFor: const Duration(seconds: 3),
      onSoundLevelChange: (double level) {
        // Android reports roughly -2..10 dB.
        final normalized = ((level + 2) / 12).clamp(0.0, 1.0).toDouble();
        if (normalized > _speechLevel) _touch();
        if (onLevel != null) onLevel(normalized);
      },
      listenOptions: SpeechListenOptions(
        partialResults: true,
        cancelOnError: true,
        listenMode: ListenMode.confirmation,
      ),
    );
  }

  void _armWatch(void Function()? onTimeout) {
    _clearWatch();
    _onSessionTimeout = onTimeout;
    _hardTimer = Timer(_hardLimit, _forceEnd);
    _idleTimer = Timer(_idleLimit, _forceEnd);
  }

  /// Called on real activity (words or loud sound): the user is still talking.
  void _touch() {
    if (_hardTimer == null) return;
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleLimit, _forceEnd);
  }

  void _clearWatch() {
    _hardTimer?.cancel();
    _idleTimer?.cancel();
    _stopTimer?.cancel();
    _hardTimer = null;
    _idleTimer = null;
    _stopTimer = null;
    _onSessionTimeout = null;
  }

  /// Releases a recognizer that did not end by itself and tells the UI, which
  /// still holds any partial text that was heard.
  Future<void> _forceEnd() async {
    final callback = _onSessionTimeout;
    _clearWatch();
    try {
      await _stt.cancel();
    } catch (_) {}
    callback?.call();
  }

  Future<void> stopListening() async {
    // stop() should deliver the final result; if nothing comes back, the
    // session is released instead of staying stuck.
    _stopTimer?.cancel();
    _stopTimer = Timer(_stopGrace, _forceEnd);
    try {
      await _stt.stop();
    } catch (_) {}
  }

  Future<void> cancelListening() async {
    _clearWatch();
    try {
      await _stt.cancel();
    } catch (_) {}
  }

  /// Reads [text] aloud and completes when the speech has finished
  /// (or was stopped).
  Future<void> speak(String text, VoiceLanguage selected) async {
    final clean = _cleanForSpeech(text);
    if (clean.isEmpty) return;

    final code = _ttsLocaleFor(clean, selected);

    await _tts.awaitSpeakCompletion(true);

    final available = await _tts.isLanguageAvailable(code);
    if (available == true || available == 1) {
      await _tts.setLanguage(code);
    }

    await _tts.setSpeechRate(0.5);
    await _tts.setPitch(1.0);
    await _tts.speak(clean);
  }

  Future<void> stopSpeaking() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }

  Future<void> dispose() async {
    await cancelListening();
    await stopSpeaking();
  }

  static final RegExp _arabic = RegExp(r'[؀-ۿ]');

  String _ttsLocaleFor(String text, VoiceLanguage selected) {
    if (_arabic.hasMatch(text)) return 'ar-SA';
    if (selected.isArabic) return 'en-US';
    return selected.ttsLocale;
  }

  /// Removes things that sound bad when read aloud (markdown, code, links).
  String _cleanForSpeech(String text) {
    var out = text
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
        .replaceAll(RegExp(r'https?://\S+'), ' ')
        .replaceAll(RegExp(r'[*#`_>~|]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (out.length > _maxSpokenChars) {
      out = out.substring(0, _maxSpokenChars);
    }
    return out;
  }
}
