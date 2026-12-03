import 'world_store.dart';

/// سياق «حياة Nemo في العالم الافتراضي» لمحادثة المستخدم معه.
///
/// يقرأ سجل Nemo المحفوظ فعلاً (ملفه في مخزن العالم) ويختار منه ما يخص سؤال
/// المستخدم، ثم يصوغه عناصر بالشكل الذي يقبله الخادم لسياق الهاتف
/// (`kind/id/storage/source/status/text`) مع `source = world_life`.
///
/// لماذا قناة منفصلة عن بوابة خصوصية العقل الشخصي (DenyAll)؟ لأن هذه ذكريات
/// حياة افتراضية لوكيل (لا بيانات شخصية للمستخدم الحقيقي). ولأن بوابة العقل
/// الشخصي تبقى كما هي: لا يخرج منها شيء.
///
/// لا اختلاق: إن كان السؤال عن حياته ولم يوجد ما يخصه يُرسَل عنصر صريح
/// «لا أتذكر» بدل ترك النموذج يخمّن.
class WorldLifeContext {
  WorldLifeContext({required WorldStore store}) : _store = store;

  final WorldStore _store;

  static const String source = 'world_life';
  static const int maxItems = 8;
  static const int maxItemChars = 380;

  /// عناصر الخادم لرسالة واحدة. لا ترمي أبداً.
  Future<List<Map<String, Object?>>> wireFor(String message) async {
    try {
      final rec = await _store.readRecord('nemo');
      if (rec == null) return const <Map<String, Object?>>[];
      return buildWire(rec, message);
    } catch (_) {
      return const <Map<String, Object?>>[];
    }
  }

  // ------------------------------------------------------------ تطبيع
  static String norm(String input) {
    var t = input.toLowerCase();
    t = t.replaceAll(RegExp('[\u064B-\u0652\u0640]'), '');
    t = t
        .replaceAll(RegExp('[إأآٱ]'), 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي');
    t = t.replaceAll(RegExp('[^\u0621-\u064Aa-z0-9\\s]'), ' ');
    return t.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static const Set<String> _stop = {
    'في', 'من', 'على', 'الي', 'عن', 'ما', 'ماذا', 'هل', 'كان', 'كنت', 'انت',
    'انا', 'هو', 'هي', 'هذا', 'هذه', 'ذلك', 'لم', 'لا', 'نعم', 'و', 'او', 'ثم',
    'كل', 'مع', 'بين', 'الذي', 'التي', 'اي', 'كيف', 'لماذا', 'متي', 'اين', 'قد',
    'كم', 'لقد', 'اليوم',
  };

  static String _stem(String w) {
    if (w.length > 4 && w.startsWith('ال')) return w.substring(2);
    return w;
  }

  static List<String> tokens(String s) => [
        for (final w in norm(s).split(' '))
          if (w.length > 1 && !_stop.contains(w)) _stem(w),
      ];

  // ------------------------------------------------------------ النوايا
  static const Map<String, List<String>> _intents = {
    'identity': ['اسمك', 'من انت', 'عمرك', 'مهنتك', 'وظيفتك', 'تخصصك', 'تعمل'],
    'today': ['اليوم', 'فعلت', 'صباح', 'مساء'],
    'match': ['مباراه', 'مباريات', 'لعبت', 'فاز', 'فزت', 'خسرت', 'هدف', 'ملعب', 'فريقك', 'كره'],
    'uni': ['جامعه', 'درست', 'تدرس', 'درس', 'دروس', 'محاضره', 'اختبار', 'امتحان', 'ماده', 'سنه', 'علامه'],
    'market': ['سوق', 'اشتريت', 'تشتري', 'سعر', 'اسعار', 'محل', 'تسوق', 'ميزانيه', 'رصيد', 'منتج'],
    'dream': ['تحلم', 'حلم', 'احلام', 'تصبح', 'طموح', 'مستقبل', 'اهداف', 'هدفك'],
    'people': ['قابلت', 'صديق', 'اصدقاء', 'تعرف', 'علاقه', 'جيران', 'تحدثت'],
  };

  static String? intentOf(String message) {
    final nq = norm(message);
    final tq = tokens(message);
    String? best;
    var bestScore = 0;
    _intents.forEach((name, words) {
      var sc = 0;
      for (final w in words) {
        final nw = norm(w);
        if (nw.contains(' ')) {
          if (nq.contains(nw)) sc += 3;
          continue;
        }
        final sw = _stem(nw);
        for (final t in tq) {
          if (t == sw || (sw.length >= 4 && t.startsWith(sw))) {
            sc += 2;
            break;
          }
        }
      }
      if (sc > bestScore) {
        bestScore = sc;
        best = name;
      }
    });
    return best;
  }

  // ------------------------------------------------------------ البناء
  static List<Map<String, Object?>> buildWire(Map<String, dynamic> rec, String message) {
    final intent = intentOf(message);
    final lines = <_Line>[];

    final mem = _list(_map(rec['memory'])['private'])
        .where((m) => m is Map && '${m['status']}' != 'disabled')
        .map((m) => Map<String, dynamic>.from(m as Map))
        .toList();
    final know = _list(rec['knowledge'])
        .whereType<Map>()
        .where((k) => '${k['status']}' != 'disabled')
        .map((k) => Map<String, dynamic>.from(k))
        .toList();
    final exps = _list(rec['experiences'])
        .whereType<Map>()
        .where((k) => '${k['status']}' != 'disabled')
        .map((k) => Map<String, dynamic>.from(k))
        .toList();
    final nowT = _num(_map(rec['meta'])['updatedAt']) ?? 0;
    final today = (nowT / 1440).floor();

    List<Map<String, dynamic>> lastKinds(Set<String> kinds, int n) {
      final l = mem.where((m) => kinds.contains('${m['kind']}')).toList();
      return l.length > n ? l.sublist(l.length - n) : l;
    }

    void addMem(Map<String, dynamic> m, String tag) {
      final src = _map(m['source']);
      final text = '${m['text']}';
      lines.add(_Line(
        'memory',
        'wl_${m['id']}',
        '$tag$text${_srcTail(src, m['t'])}',
      ));
    }

    final profile = _map(rec['profile']);
    final ident = _map(rec['identity']);
    if (intent == 'identity') {
      lines.add(_Line(
        'memory',
        'wl_identity',
        'أنا ${ident['nameAr'] ?? 'Nemo'}'
            '${profile['surname'] != null ? ' ${profile['surname']}' : ''}'
            '${profile['age'] != null ? '، عمري ${profile['age']} سنة' : ''}'
            '${profile['profession'] != null ? '، مهنتي ${profile['profession']}' : ''}'
            '${profile['specialty'] != null ? ' (تخصصي: ${profile['specialty']})' : ''}.',
      ));
    } else if (intent == 'today') {
      final l = mem.where((m) => (_num(m['day']) ?? -1).floor() == today).toList();
      for (final m in l.length > 5 ? l.sublist(l.length - 5) : l) {
        addMem(m, 'اليوم: ');
      }
    } else if (intent == 'match') {
      for (final m in lastKinds({'match', 'milestone'}, 3)) {
        addMem(m, '');
      }
      final st = _map(_map(rec['sport'])['stats']);
      if (st['played'] != null) {
        lines.add(_Line(
          'memory',
          'wl_sport_stats',
          'إجمالي مبارياتي في العالم الافتراضي: لعبت ${st['played']}، فزت ${st['won']}، تعادلت ${st['drawn']}، خسرت ${st['lost']}، وسجلت ${st['goals']} هدفاً.',
        ));
      }
    } else if (intent == 'uni') {
      final u = _map(rec['univ']);
      if (u['year'] != null) {
        lines.add(_Line(
          'memory',
          'wl_univ_status',
          'أدرس في جامعة العالم الافتراضي: السنة ${u['year']}، الفصل ${u['semester']}.',
        ));
      }
      for (final m in lastKinds({'lesson', 'exam'}, 4)) {
        addMem(m, '');
      }
    } else if (intent == 'market') {
      final w = _map(rec['wallet']);
      if (w['balance'] != null) {
        lines.add(_Line('memory', 'wl_wallet', 'رصيدي الافتراضي الآن ${w['balance']} عملة.'));
      }
      for (final m in lastKinds({'purchase'}, 4)) {
        addMem(m, '');
      }
      final pk = know.where((k) => '${_map(k['source'])['type']}' == 'market').toList();
      for (final k in pk.length > 3 ? pk.sublist(pk.length - 3) : pk) {
        lines.add(_Line('knowledge', 'wl_${k['id']}', '${k['topic']}: ${k['text']}'));
      }
    } else if (intent == 'dream') {
      for (final d in _list(rec['dreams']).whereType<Map>()) {
        lines.add(_Line('memory', 'wl_dream_${d['id']}', 'حلمي: ${d['text']}'));
      }
      for (final g in _list(rec['goals']).whereType<Map>().take(3)) {
        final p = _num(g['progress']) ?? 0;
        lines.add(_Line('memory', 'wl_goal_${g['id']}', 'هدفي «${g['text']}» وصلت فيه إلى ${(p * 100).round()}٪.'));
      }
    } else if (intent == 'people') {
      for (final m in lastKinds({'meet', 'chat'}, 4)) {
        addMem(m, '');
      }
    }

    if (lines.isEmpty) {
      // استرجاع بالكلمات المفتاحية عبر الذكريات والمعارف والتجارب.
      final q = tokens(message);
      if (q.isNotEmpty) {
        final scored = <MapEntry<_Line, double>>[];
        void consider(String kind, Map<String, dynamic> it, String text, String srcTail) {
          final tt = tokens(text);
          var hit = 0;
          for (final w in q) {
            for (final t in tt) {
              if (t == w || (w.length > 3 && t.startsWith(w))) {
                hit++;
                break;
              }
            }
          }
          if (hit == 0) return;
          final imp = _num(it['importance']) ?? 0.5;
          scored.add(MapEntry(_Line(kind, 'wl_${it['id']}', '$text$srcTail'), hit / q.length * 2 + imp * 0.6));
        }

        for (final m in mem) {
          consider('memory', m, '${m['text']}', _srcTail(_map(m['source']), m['t']));
        }
        for (final k in know) {
          consider('knowledge', k, '${k['topic']}: ${k['text']}', _srcTail(_map(k['source']), k['learnedAt']));
        }
        for (final e in exps) {
          consider('experience', e, '${e['text']}', _srcTail(_map(e['source']), e['t']));
        }
        scored.sort((a, b) => b.value.compareTo(a.value));
        for (final e in scored.take(5)) {
          lines.add(e.key);
        }
      }
    }

    if (lines.isEmpty) {
      if (intent == null) return const <Map<String, Object?>>[];
      lines.add(_Line(
        'memory',
        'wl_none',
        'لا أتذكر شيئاً عن هذا في حياتي داخل العالم الافتراضي، فلا أخترع إجابة.',
      ));
    }

    final out = <Map<String, Object?>>[];
    final seen = <String>{};
    for (final l in lines) {
      if (out.length >= maxItems) break;
      final id = _safeId(l.id);
      if (!seen.add(id)) continue;
      var text = '[حياتي الافتراضية] ${l.text}'.trim();
      if (text.length > maxItemChars) text = text.substring(0, maxItemChars);
      out.add(<String, Object?>{
        'kind': l.kind,
        'id': id,
        'storage': 'phone',
        'source': source,
        'status': 'active',
        'text': text,
      });
    }
    return out;
  }

  static String _srcTail(Map<String, dynamic> src, Object? t) {
    final type = src['type'];
    final day = t is num ? ' — اليوم ${(t / 1440).floor() + 1}' : '';
    return type == null ? day : ' (المصدر: $type$day)';
  }

  static String _safeId(String id) {
    final b = StringBuffer();
    for (final u in id.runes) {
      final ok = (u >= 0x30 && u <= 0x39) ||
          (u >= 0x41 && u <= 0x5A) ||
          (u >= 0x61 && u <= 0x7A) ||
          u == 0x5F ||
          u == 0x2D ||
          u == 0x2E;
      if (ok) {
        b.writeCharCode(u);
      } else {
        b.write('x${u.toRadixString(16)}');
      }
    }
    final s = b.toString();
    return s.length <= 64 ? s : s.substring(0, 64);
  }

  static Map<String, dynamic> _map(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  static List<dynamic> _list(Object? v) => v is List ? v : const <dynamic>[];
  static num? _num(Object? v) => v is num ? v : null;
}

class _Line {
  const _Line(this.kind, this.id, this.text);
  final String kind;
  final String id;
  final String text;
}
