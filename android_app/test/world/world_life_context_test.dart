// اختبارات سياق حياة Nemo للمحادثة (لم تُشغَّل في بيئة الإعداد: لا SDK).
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/world/world_life_context.dart';

Map<String, dynamic> rec() => {
      'id': 'nemo',
      'identity': {'nameAr': 'نيمو'},
      'profile': {'surname': 'الإدريسي', 'age': 26, 'profession': 'مطوّر', 'specialty': 'الذكاء الاصطناعي'},
      'meta': {'updatedAt': 3000},
      'memory': {
        'private': [
          {'id': 'm1', 'kind': 'match', 'day': 2, 't': 2900, 'text': 'لعبت المباراة رقم 1 وفزنا 3–2', 'source': {'type': 'match', 'ref': '1'}},
          {'id': 'm2', 'kind': 'lesson', 'day': 2, 't': 2950, 'text': 'درست «ما هو البرنامج؟» ونجحت', 'source': {'type': 'lesson', 'ref': 'ai101.L1'}},
          {'id': 'm3', 'kind': 'purchase', 'day': 1, 't': 1500, 'text': 'اشتريت خبزاً من المخبز', 'source': {'type': 'market', 'ref': 'bakery:bread'}},
          {'id': 'm4', 'kind': 'visit', 'day': 2, 't': 2800, 'text': 'زرت الجامعة', 'status': 'disabled'},
        ],
      },
      'knowledge': [
        {'id': 'k1', 'topic': 'سعر خبز', 'text': 'الخبز بسعر 1', 'source': {'type': 'market'}, 'learnedAt': 1500},
      ],
      'experiences': [],
      'dreams': [
        {'id': 'd0', 'text': 'أن أصبح مطوّراً يبني أنظمة تتعلم'},
      ],
      'goals': [
        {'id': 'p0', 'text': 'أن أتعلم شيئاً جديداً كل يوم', 'progress': 0.25},
      ],
      'sport': {'stats': {'played': 1, 'won': 1, 'drawn': 0, 'lost': 0, 'goals': 1}},
      'univ': {'year': 1, 'semester': 1},
      'wallet': {'balance': 80},
    };

void main() {
  test('سؤال المباراة يعيد ذكرى المباراة بمصدرها', () {
    final w = WorldLifeContext.buildWire(rec(), 'هل لعبت مباراة؟ ومن فاز؟');
    expect(w.any((i) => '${i['text']}'.contains('المباراة رقم 1')), isTrue);
    expect(w.every((i) => i['source'] == 'world_life' && i['storage'] == 'phone'), isTrue);
  });

  test('سؤال الحلم يعيد الأحلام والأهداف', () {
    final w = WorldLifeContext.buildWire(rec(), 'ماذا تحلم أن تصبح؟');
    expect(w.any((i) => '${i['text']}'.contains('أصبح مطوّراً')), isTrue);
  });

  test('العنصر المعطل لا يُرسل', () {
    final w = WorldLifeContext.buildWire(rec(), 'ماذا درست في الجامعة؟');
    expect(w.any((i) => '${i['text']}'.contains('زرت الجامعة')), isFalse);
    expect(w.any((i) => '${i['text']}'.contains('ونجحت')), isTrue);
  });

  test('سؤال عن حياته بلا ذكرى يعيد عنصر لا أتذكر', () {
    final r = rec();
    (r['memory'] as Map)['private'] = <dynamic>[];
    r['sport'] = {};
    final w = WorldLifeContext.buildWire(r, 'هل لعبت مباراة؟');
    expect(w.length, 1);
    expect('${w.first['text']}', contains('لا أتذكر'));
  });

  test('سؤال عام بلا نية لا يضيف شيئاً', () {
    expect(WorldLifeContext.buildWire(rec(), 'ما عاصمة فرنسا؟'), isEmpty);
  });

  test('المعرّفات آمنة للخادم والعدد محدود', () {
    final w = WorldLifeContext.buildWire(rec(), 'ماذا فعلت اليوم؟');
    expect(w.length, lessThanOrEqualTo(WorldLifeContext.maxItems));
    for (final i in w) {
      expect(RegExp(r'^[A-Za-z0-9_.:\-]{1,64}$').hasMatch('${i['id']}'), isTrue);
    }
  });
}
