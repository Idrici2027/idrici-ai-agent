// اختبارات الدوال الخالصة في جسر عقل Nemo (لم تُشغَّل في بيئة الإعداد: لا SDK).
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/world/world_brain_sink.dart';

void main() {
  test('memoryId ASCII فقط وثابت وبحد 64', () {
    final a = WorldBrainSink.memoryId('knowledge', 'k_الجو');
    final b = WorldBrainSink.memoryId('knowledge', 'k_الجو');
    expect(a, b);
    expect(RegExp(r'^[A-Za-z0-9_.:\-]{1,64}$').hasMatch(a), isTrue);
    expect(WorldBrainSink.memoryId('memory', 'm' * 200).length, lessThanOrEqualTo(64));
    expect(WorldBrainSink.memoryId('memory', 'm1'), 'world_nemo_memory_m1');
  });

  test('contentFor يضع الوسم ويحمل النص', () {
    final c = WorldBrainSink.contentFor('memory', {'id': 'm1', 'text': 'لعبت مباراة'});
    expect(c, startsWith(WorldBrainSink.prefix));
    expect(c, contains('لعبت مباراة'));
  });

  test('contentFor للمعرفة والكلمة والتجربة', () {
    expect(WorldBrainSink.contentFor('knowledge', {'topic': 'بت', 'text': 'أصغر وحدة'}), contains('بت: أصغر وحدة'));
    expect(WorldBrainSink.contentFor('word', {'w': 'خلية', 'def': 'وحدة بناء'}), contains('خلية'));
    final e = WorldBrainSink.contentFor('experience', {'text': 'فزت', 'outcome': 'success', 'lesson': 'التعاون'});
    expect(e, contains('نجاح'));
    expect(e, contains('التعاون'));
  });

  test('عنصر بلا نص لا يُنسخ', () {
    expect(WorldBrainSink.contentFor('memory', {'id': 'm1'}), isNull);
    expect(WorldBrainSink.contentFor('word', {'def': 'x'}), isNull);
  });

  test('metadata تحمل المصدر والتاريخ', () {
    final m = WorldBrainSink.metadataFor('memory', {
      'id': 'm9', 'kind': 'match', 't': 120.5, 'at': '2026-12-03T10:00:00Z',
      'source': {'type': 'match', 'ref': '3'},
    });
    expect(m['world'], isTrue);
    expect(m['world_source'], {'type': 'match', 'ref': '3'});
    expect(m['world_time'], 120.5);
  });
}
