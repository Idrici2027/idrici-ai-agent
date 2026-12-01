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
  Future<bool>? _initFuture;
  void Function(String status)? _uiStatus;
  void Function(String error)? _uiError;

  // Supported recognition locales. Fetched once (ideally at screen start, see
  // [warmUp]) so pressing the microphone never waits for this lookup.
  List<LocaleName>? _locales;
  Future<void>? _localesFuture;
  bool _localesGaveUp = false;

  /// The locale id passed to the recognizer in the last session (diagnostics).
  String? lastLocaleId;

  // Listening-session guard. Some recognizers (seen on Android 13) can stay
  // in "listening" forever without delivering a result, a status or an error.
  // These limits only end a session that is truly silent/stuck; a normal
  // session is ended by the recognizer itself well before they fire.
  //
  // The start limit covers the time until the recognizer is really ready
  // ("listening" status, first sound or first words). The idle and hard limits
  // only start counting after that, so slow recognizer start-up never eats
  // into the user's listening time.
  static const Duration _startLimit = Duration(seconds: 8);
  static const Duration _hardLimit = Duration(seconds: 70); // > _listenFor
  static const Duration _idleLimit = Duration(seconds: 12);
  static const Duration _stopGrace = Duration(seconds: 5);
  static const Duration _localesLimit = Duration(seconds: 4);
  static const Duration _localesWait = Duration(milliseconds: 1500);
  static const Duration _listenFor = Duration(seconds: 60);
  static const Duration _pauseFor = Duration(seconds: 4);
  static const double _speechLevel = 0.3;

  Timer? _startTimer;
  Timer? _hardTimer;
  Timer? _idleTimer;
  Timer? _stopTimer;
  void Function()? _onSessionTimeout;

  bool _watching = false;
  // True from the moment listen() is called until the recognizer reports that
  // it is really running. Late "done"/"notListening" events of a previous,
  // cancelled session arrive in this window and must not end the new session.
  bool _awaitingStart = false;
  bool _deviceEmitsListening = false;
  int _listenToken = 0;

  bool get isListening => _stt.isListening;

  /// Prepares speech recognition (asks for the microphone permission the
  /// first time). Returns false if recognition is not available.
  Future<bool> initSpeech({
    required void Function(String status) onStatus,
    required void Function(String error) onError,
  }) {
    if (_sttReady) return Future.value(true);
    return _initFuture ??= _doInit(onStatus, onError).whenComplete(() {
      _initFuture = null;
    });
  }

  Future<bool> _doInit(
    void Function(String status) onStatus,
    void Function(String error) onError,
  ) async {
    _uiStatus = onStatus;
    _uiError = onError;
    try {
      _sttReady = await _stt.initialize(
        onStatus: _handleStatus,
        onError: (error) {
          _clearWatch();
          _uiError?.call(error.errorMsg);
        },
      );
    } catch (_) {
      _sttReady = false;
    }
    return _sttReady;
  }

  void _handleStatus(String status) {
    if (status == 'listening') {
      _deviceEmitsListening = true;
      _markLive();
    } else if (status == 'done' || status == 'notListening') {
      // Stale end-of-session event from the previous (cancelled) session.
      if (_deviceEmitsListening && _awaitingStart) return;
      if (status == 'done') _clearWatch();
    }
    _uiStatus?.call(status);
  }

  /// Prepares the recognizer and the locale list ahead of the first press, so
  /// the microphone starts as soon as the button is pressed. Call it only
  /// when the microphone permission is already granted.
  Future<void> warmUp({
    required void Function(String status) onStatus,
    required void Function(String error) onError,
  }) async {
    final ready = await initSpeech(onStatus: onStatus, onError: onError);
    if (!ready) return;
    try {
      await _ensureLocales().timeout(_localesLimit);
    } catch (_) {}
  }

  Future<void> _ensureLocales() => _localesFuture ??= _fetchLocales();

  Future<void> _fetchLocales() async {
    try {
      final list = await _stt.locales().timeout(_localesLimit);
      if (list.isEmpty) {
        _localesGaveUp = true;
      } else {
        _locales = list;
      }
    } catch (_) {
      _localesGaveUp = true;
    }
  }

  /// Always returns a locale id for the language the user chose. It never
  /// returns null: with no locale the recognizer falls back to the phone's
  /// default language, which is what turned Arabic speech into Latin letters.
  Future<String> _localeFor(String wanted) async {
    if (_locales == null && !_localesGaveUp) {
      try {
        await _ensureLocales().timeout(_localesWait);
      } catch (_) {}
    }
    final ids = _locales?.map((l) => l.localeId).toList() ?? const <String>[];
    final id = pickLocale(ids, wanted);
    lastLocaleId = id;
    return id;
  }

  /// Chooses the recognition locale for [wanted] among the [supported] ids:
  /// exact match first (ar_DZ), then the generic language (ar), then another
  /// country of the same language (ar_SA). When the list is empty or does not
  /// know the language, [wanted] itself is used instead of the phone default.
  static String pickLocale(List<String> supported, String wanted) {
    if (supported.isEmpty) return wanted;

    String norm(String id) => id.replaceAll('-', '_').toLowerCase();
    final target = norm(wanted);
    final language = target.split('_').first;

    for (final id in supported) {
      if (norm(id) == target) return id;
    }
    for (final id in supported) {
      if (norm(id) == language) return id;
    }
    for (final id in supported) {
      if (norm(id).startsWith('${language}_')) return id;
    }
    return wanted;
  }

  /// Starts listening. [onText] receives partial results while the user is
  /// talking and a final one at the end. [onLevel] receives 0..1 loudness.
  Future<void> listen({
    required VoiceLanguage language,
    required SpeechTextCallback onText,
    void Function(double level)? onLevel,
    void Function()? onSessionTimeout,
  }) async {
    final token = ++_listenToken;

    // Bounded and normally instant (cached by warmUp).
    final locale = await _localeFor(language.sttLocale);
    if (token != _listenToken) return; // cancelled while preparing

    // The stuck-session guard starts here, right before the recognizer start,
    // so the preparation above is not charged to the listening time.
    _armWatch(onSessionTimeout);

    try {
      await _stt.listen(
        onResult: (SpeechRecognitionResult result) {
          if (token != _listenToken) return;
          if (result.finalResult) {
            _clearWatch();
          } else if (result.recognizedWords.isNotEmpty) {
            _touch();
          }
          onText(result.recognizedWords, result.finalResult);
        },
        localeId: locale,
        listenFor: _listenFor,
        pauseFor: _pauseFor,
        onSoundLevelChange: (double level) {
          if (token != _listenToken) return;
          // Android reports roughly -2..10 dB.
          final normalized = ((level + 2) / 12).clamp(0.0, 1.0).toDouble();
          if (normalized > _speechLevel) _touch();
          if (onLevel != null) onLevel(normalized);
        },
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          // Free-form dictation: "confirmation" is meant for one-word answers
          // and ends the session too early on full sentences.
          listenMode: ListenMode.dictation,
        ),
      );
    } catch (_) {
      _clearWatch();
      rethrow;
    }
  }

  void _armWatch(void Function()? onTimeout) {
    _clearWatch();
    _watching = true;
    _awaitingStart = true;
    _onSessionTimeout = onTimeout;
    _startTimer = Timer(_startLimit, _forceEnd);
  }

  /// The recognizer is really running (status, sound or words): the start
  /// limit is replaced by the idle/hard limits.
  void _markLive() {
    if (!_watching) return;
    _awaitingStart = false;
    _startTimer?.cancel();
    _startTimer = null;
    _hardTimer ??= Timer(_hardLimit, _forceEnd);
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleLimit, _forceEnd);
  }

  /// Called on real activity (words or loud sound): the user is still talking.
  void _touch() => _markLive();

  void _clearWatch() {
    _startTimer?.cancel();
    _hardTimer?.cancel();
    _idleTimer?.cancel();
    _stopTimer?.cancel();
    _startTimer = null;
    _hardTimer = null;
    _idleTimer = null;
    _stopTimer = null;
    _onSessionTimeout = null;
    _watching = false;
    _awaitingStart = false;
  }

  /// Releases a recognizer that did not end by itself and tells the UI, which
  /// still holds any partial text that was heard.
  Future<void> _forceEnd() async {
    final callback = _onSessionTimeout;
    _clearWatch();
    _listenToken++; // late results of the released session are ignored
    try {
      await _stt.cancel();
    } catch (_) {}
    callback?.call();
  }

  Future<void> stopListening() async {
    // stop() should deliver the final result (it can take a few seconds on a
    // slow, online recognizer); if nothing comes back, the session is released
    // instead of staying stuck.
    _stopTimer?.cancel();
    _stopTimer = Timer(_stopGrace, _forceEnd);
    try {
      await _stt.stop();
    } catch (_) {}
  }

  Future<void> cancelListening() async {
    _listenToken++;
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
