import 'dart:convert';

import '../brain/brain_memory.dart';
import '../brain/brain_storage.dart';
import '../brain/memory_exceptions.dart';
import '../brain/memory_repository.dart';

/// جسر حياة Nemo في العالم الافتراضي → عقله المحلي الفعلي (قاعدة SQLite).
///
/// لا يُنشئ عقلاً موازياً ولا جدولاً جديداً: يكتب في جدول `memories` الموجود
/// عبر `MemoryRepository` نفسه (الاتصال المشترك BrainStorage)، فتظهر هذه
/// الذكريات في لوحة «مخ الوكيل» ويجدها استرجاع المحادثة الحالي.
///
/// القواعد:
///  * `type` = `world_memory` / `world_knowledge` / `world_experience` /
///    `world_word` / `world_skill` و`source = system`، والنص يبدأ بالوسم
///    [prefix] ليتميز عما يخص حياة المستخدم الحقيقية.
///  * المعرّف ثابت (`world_nemo_<cat>_<itemId>`) فلا تتكرر الذكرى مهما أُعيد
///    إرسالها (إعادة تحميل العالم ترسل الكل ويتجاهل Dart المكرر).
///  * metadata تحمل المصدر والتاريخ كما سجّلهما العالم (world_source…).
///  * تعطيل/تفعيل/حذف من لوحة الوكلاء ينعكس هنا: أرشفة / استعادة / حذف نهائي
///    بعد الأرشفة (كما يفرض MemoryRepository).
///  * ذكريات الوكلاء التسعة الآخرين لا تدخل هذه القاعدة أبداً.
///  * العمليات تُنفَّذ بالتتابع (لا كتابات متزامنة) ولا يرمي أي استثناء إلى
///    خارج الصنف: العقل لا يتعطل بسبب العالم.
class WorldBrainSink {
  WorldBrainSink({required BrainStorage storage}) : _storage = storage;

  /// وسم يبدأ به نص كل ذكرى منسوخة من العالم.
  static const String prefix = '[حياتي في العالم الافتراضي] ';

  static const Map<String, String> _types = {
    'memory': 'world_memory',
    'knowledge': 'world_knowledge',
    'experience': 'world_experience',
    'word': 'world_word',
    'skill': 'world_skill',
  };

  final BrainStorage _storage;
  Future<void> _tail = Future<void>.value();
  int applied = 0;
  int failed = 0;

  /// يستقبل حمولة الجسر: قائمة JSON من {op, kind, item}. يعود عند اكتمال التنفيذ.
  Future<void> handle(String json) {
    _tail = _tail.then((_) => _apply(json)).catchError((_) {});
    return _tail;
  }

  Future<void> _apply(String json) async {
    List<dynamic> ops;
    try {
      final decoded = jsonDecode(json);
      if (decoded is! List) return;
      ops = decoded;
    } catch (_) {
      return;
    }
    MemoryRepository repo;
    try {
      final status = await _storage.initialize();
      if (!status.isInitialized) return;
      repo = MemoryRepository(_storage.database);
    } catch (_) {
      return;
    }
    for (final raw in ops) {
      if (raw is! Map) continue;
      try {
        _applyOne(repo, Map<String, dynamic>.from(raw));
        applied++;
      } catch (_) {
        failed++; // عنصر واحد معيب لا يوقف البقية
      }
    }
  }

  void _applyOne(MemoryRepository repo, Map<String, dynamic> op) {
    final kind = '${op['kind']}';
    final name = '${op['op']}';
    final item = op['item'];
    if (item is! Map) return;
    final itemId = '${item['id']}';
    if (itemId.isEmpty || itemId == 'null') return;

    if (kind == 'item') {
      _applyStatusOp(repo, name, itemId);
      return;
    }
    final type = _types[kind];
    if (type == null) return;
    if ('${item['status']}' == 'disabled') return;
    final content = contentFor(kind, Map<String, dynamic>.from(item));
    if (content == null) return;
    final id = memoryId(kind, itemId);
    final meta = metadataFor(kind, Map<String, dynamic>.from(item));
    if (name == 'update') {
      final existing = repo.getById(id);
      if (existing != null) {
        if (existing.content != content) {
          repo.update(id, content: content, metadata: meta);
        }
        return;
      }
    }
    try {
      repo.create(
        id: id,
        content: content,
        type: type,
        source: MemorySource.system,
        metadata: meta,
        onDuplicate: DuplicatePolicy.returnExisting,
      );
    } on MemoryDuplicateIdException {
      // موجودة من قبل: لا شيء يُكتب.
    }
  }

  /// disable / enable / delete: المعرّف لا يحمل فئته، فنجرّب الفئات المعروفة.
  void _applyStatusOp(MemoryRepository repo, String op, String itemId) {
    for (final kind in _types.keys) {
      final id = memoryId(kind, itemId);
      final m = repo.getById(id);
      if (m == null) continue;
      if (op == 'disable') {
        if (!m.isArchived) repo.archive(id);
      } else if (op == 'enable') {
        if (m.isArchived) repo.restore(id);
      } else if (op == 'delete') {
        if (!m.isArchived) repo.archive(id);
        repo.delete(id, confirm: true, detachLinks: true);
      }
      return;
    }
  }

  /// معرّف الذاكرة في قاعدة العقل (ASCII فقط؛ الحروف الأخرى تُحوَّل إلى hex).
  static String memoryId(String kind, String itemId) {
    final b = StringBuffer('world_nemo_${kind}_');
    for (final u in itemId.runes) {
      final ok = (u >= 0x30 && u <= 0x39) ||
          (u >= 0x41 && u <= 0x5A) ||
          (u >= 0x61 && u <= 0x7A) ||
          u == 0x5F ||
          u == 0x2D;
      if (ok) {
        b.writeCharCode(u);
      } else {
        b.write('x${u.toRadixString(16)}');
      }
    }
    final s = b.toString();
    return s.length <= 64 ? s : s.substring(0, 64);
  }

  static String? contentFor(String kind, Map<String, dynamic> item) {
    String? body;
    switch (kind) {
      case 'memory':
        body = _s(item['text']);
        break;
      case 'knowledge':
        final topic = _s(item['topic']);
        final text = _s(item['text']);
        if (text == null) return null;
        body = topic == null ? text : '$topic: $text';
        break;
      case 'experience':
        final text = _s(item['text']);
        if (text == null) return null;
        final lesson = _s(item['lesson']);
        final outcome = {
          'success': 'نجاح',
          'failure': 'إخفاق',
          'neutral': 'محايدة',
        }['${item['outcome']}'];
        body = [text, if (outcome != null) '(النتيجة: $outcome)', if (lesson != null) 'الدرس: $lesson']
            .join(' ');
        break;
      case 'word':
        final w = _s(item['w']);
        final d = _s(item['def']);
        if (w == null) return null;
        body = d == null ? 'كلمة: $w' : 'كلمة «$w» معناها: $d';
        break;
      case 'skill':
        final lv = item['level'];
        final pct = lv is num ? (lv * 100).round() : null;
        body = 'مهارة ${_s(item['id']) ?? ''}${pct == null ? '' : ' بمستوى $pct٪'}';
        break;
    }
    if (body == null || body.trim().isEmpty) return null;
    var out = prefix + body.trim();
    if (out.length > MemoryRepository.maxContentChars) {
      out = out.substring(0, MemoryRepository.maxContentChars);
    }
    return out;
  }

  static Map<String, dynamic> metadataFor(String kind, Map<String, dynamic> item) {
    final src = item['source'];
    return <String, dynamic>{
      'world': true,
      'agent': 'nemo',
      'world_cat': kind,
      'world_item_id': '${item['id']}',
      if (item['kind'] != null) 'world_kind': '${item['kind']}',
      if (item['t'] is num) 'world_time': item['t'],
      if (item['learnedAt'] is num) 'world_time': item['learnedAt'],
      if (item['at'] != null) 'world_saved_at': '${item['at']}',
      if (item['place'] != null) 'world_place': '${item['place']}',
      if (src is Map) 'world_source': Map<String, dynamic>.from(src),
      if (item['trust'] != null) 'world_trust': '${item['trust']}',
    };
  }

  static String? _s(Object? v) {
    if (v == null) return null;
    final s = '$v'.trim();
    return s.isEmpty ? null : s;
  }
}
