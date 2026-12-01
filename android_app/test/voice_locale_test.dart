import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/voice_service.dart';

// اختبارات اختيار Locale للتعرف الصوتي.
// الحالة: مكتوبة ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK).

void main() {
  group('VoiceService.pickLocale', () {
    test('exact match wins (ar_DZ)', () {
      expect(
        VoiceService.pickLocale(['fr_FR', 'ar_SA', 'ar_DZ'], 'ar_DZ'),
        'ar_DZ',
      );
    });

    test('generic language is preferred over another country', () {
      expect(
        VoiceService.pickLocale(['ar_SA', 'ar', 'en_US'], 'ar_DZ'),
        'ar',
      );
    });

    test('another country of the same language is used', () {
      expect(
        VoiceService.pickLocale(['en_US', 'ar_EG'], 'ar_DZ'),
        'ar_EG',
      );
    });

    test('dash and underscore forms are matched', () {
      expect(VoiceService.pickLocale(['fr-FR', 'en-US'], 'fr_FR'), 'fr-FR');
    });

    test('empty or unknown list keeps the wanted locale, never null', () {
      expect(VoiceService.pickLocale([], 'ar_DZ'), 'ar_DZ');
      expect(VoiceService.pickLocale(['fr_FR', 'en_US'], 'ar_DZ'), 'ar_DZ');
    });

    test('does not mix languages', () {
      expect(VoiceService.pickLocale(['ar_DZ', 'en_US'], 'fr_FR'), 'fr_FR');
      expect(VoiceService.pickLocale(['ar_DZ', 'en_US'], 'en_US'), 'en_US');
    });
  });
}
