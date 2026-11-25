import '../voice_service.dart';

/// C46: a thin bridge to the application's existing VoiceService.
/// It does not create another STT/TTS engine or change the UI's language state.
class VoiceAdapter {
  const VoiceAdapter(this.service);
  final VoiceService service;

  bool get isListening => service.isListening;

  Future<bool> initialize({required void Function(String) onStatus,
      required void Function(String) onError}) =>
      service.initSpeech(onStatus: onStatus, onError: onError);

  Future<void> listen({required VoiceLanguage language,
      required void Function(String text, bool isFinal) onText,
      void Function(double level)? onLevel}) =>
      service.listen(language: language, onText: onText, onLevel: onLevel);

  Future<void> speak(String text, VoiceLanguage language) => service.speak(text, language);
  Future<void> stop() => service.stopListening();
  Future<void> stopSpeaking() => service.stopSpeaking();
}
