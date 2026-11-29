import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'brain/method_library.dart';
import 'idrici_design.dart' show IdriciColors;
import 'idrici_icons.dart';

/// شاشات «مكتبة الأساليب» (C3). كلها شاشات كاملة مستقلة **بلا أفاتار**، عربية
/// من اليمين لليسار، وتعمل فوق [MethodLibrary] الذي يعيد استخدام مستودعات
/// العقل الموجودة. لا منطق بحث أو تعلّم هنا: العرض والإدخال فقط.

const Color _accent = IdriciColors.accent;
const Color _surface = IdriciColors.surfaceLow;
const Color _muted = IdriciColors.textDim;

/// يلفّ الشاشة بالاتجاه العربي (التطبيق نفسه قد يكون LTR).
Widget _rtl(Widget child) =>
    Directionality(textDirection: TextDirection.rtl, child: child);

void _snack(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

String _dateText(DateTime? d) {
  if (d == null) return '—';
  final l = d.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
}

Color _statusColor(MethodStatus s) {
  switch (s) {
    case MethodStatus.added:
      return IdriciColors.warn;
    case MethodStatus.researching:
      return IdriciColors.info;
    case MethodStatus.learned:
      return IdriciColors.ok;
    case MethodStatus.ready:
      return _accent;
    case MethodStatus.failed:
      return IdriciColors.danger;
  }
}

const Map<String, String> _questionTypeNames = {
  'theory': 'نظري',
  'analysis': 'تحليلي',
  'calculation': 'حسابي',
  'proof': 'إثبات واشتقاق',
  'practical': 'تطبيق عملي وتحليل بيانات',
  'critique': 'مقارنة نقدية واقتراح حلول',
};

// ======================================================================
// الصفحة الرئيسية: ثلاثة أزرار
// ======================================================================

class MethodLibraryScreen extends StatefulWidget {
  const MethodLibraryScreen({super.key, required this.library});
  final MethodLibrary library;

  @override
  State<MethodLibraryScreen> createState() => _MethodLibraryScreenState();
}

class _MethodLibraryScreenState extends State<MethodLibraryScreen> {
  @override
  void initState() {
    super.initState();
    // عند فتح المكتبة: إعادة محاولة الأسماء المؤجَّلة وتحديث المتقادم إن توفر
    // الاتصال. صامت: الفشل يبقى ظاهراً في حالة كل أسلوب.
    unawaited(_sync());
  }

  Future<void> _sync() async {
    try {
      await widget.library.syncWhenOnline();
    } catch (_) {}
  }

  void _open(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final lib = widget.library;
    return _rtl(Scaffold(
      appBar: AppBar(title: const Text('مكتبة الأساليب')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 14),
            child: Text(
              'أضف اسم أسلوب علمي فيبحث عنه إدريسي في مصادر حقيقية ويحفظ ما '
              'تعلّمه على هاتفك، ثم اطلب شرحه أو امتحانك فيه.',
              style: TextStyle(color: _muted, height: 1.5),
            ),
          ),
          _BigButton(
            icon: IdriciIcons.addCircle,
            title: 'الأساليب',
            subtitle: 'إضافة أسلوب بكتابة اسمه، ومتابعة حالته وتفاصيله',
            onTap: () => _open(MethodsPage(library: lib)),
          ),
          _BigButton(
            icon: IdriciIcons.school,
            title: 'اشرح لي',
            subtitle: 'اختر أسلوباً ثم اللغة لشرح علمي مفصل',
            onTap: () => _open(
                MethodSetupPage(library: lib, mode: MethodSetupMode.explain)),
          ),
          _BigButton(
            icon: IdriciIcons.quiz,
            title: 'امتحنّي',
            subtitle: 'اختر أسلوباً ثم لغة الامتحان ومستواه',
            onTap: () => _open(
                MethodSetupPage(library: lib, mode: MethodSetupMode.exam)),
          ),
        ],
      ),
    ));
  }
}

class _BigButton extends StatelessWidget {
  const _BigButton({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
  final String icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: _surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                IdriciIcon(icon, color: _accent, size: 32),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Text(subtitle,
                          style: const TextStyle(color: _muted, fontSize: 13)),
                    ],
                  ),
                ),
                const IdriciIcon(IdriciIcons.back, color: IdriciColors.textFaint),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ======================================================================
// الأساليب: إضافة + قائمة الحالات
// ======================================================================

class MethodsPage extends StatefulWidget {
  const MethodsPage({super.key, required this.library});
  final MethodLibrary library;

  @override
  State<MethodsPage> createState() => _MethodsPageState();
}

class _MethodsPageState extends State<MethodsPage> {
  final TextEditingController _name = TextEditingController();
  List<MethodRecord> _items = const [];
  String? _loadError;
  bool _adding = false;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
    // السجلات تتغيّر في مكانها أثناء البحث؛ نعيد الرسم ما دام بحث جارياً.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _items.any((m) => m.status == MethodStatus.researching)) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _name.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final list = await widget.library.load();
      if (!mounted) return;
      setState(() {
        _items = list;
        _loadError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadError = '$e');
    }
  }

  Future<void> _add() async {
    if (_adding) return;
    setState(() => _adding = true);
    try {
      final rec = await widget.library.addName(_name.text);
      _name.clear();
      await _reload();
      // الاسم محفوظ الآن (حالة «مضاف»)؛ البحث يبدأ بعده دون انتظار.
      unawaited(_research(rec.id));
    } on MethodLibraryException catch (e) {
      _snack(context, e.message);
    } catch (e) {
      _snack(context, 'تعذّرت الإضافة: $e');
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _research(String id) async {
    try {
      final f = widget.library.research(id);
      await _reload();
      await f;
    } catch (e) {
      if (mounted) _snack(context, '$e');
    }
    if (mounted) await _reload();
  }

  /// التباس في الاسم: المستخدم يختار المعنى فيُعاد البحث به (S01).
  Future<void> _clarify(MethodRecord m) async {
    final pending = m.pendingClarification;
    final cands = (pending?['candidates'] as List? ?? const []);
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text((pending?['question'] ?? 'حدّد المقصود').toString()),
        children: [
          for (final c in cands)
            if (c is Map)
              SimpleDialogOption(
                onPressed: () => Navigator.of(ctx).pop(c['id'].toString()),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text((c['label'] ?? '').toString(),
                        textDirection: TextDirection.ltr),
                    if ((c['description'] ?? '').toString().isNotEmpty)
                      Text(c['description'].toString(),
                          style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
        ],
      ),
    );
    if (picked == null) return;
    try {
      final f = widget.library.clarify(m.id, picked);
      await _reload();
      await f;
    } catch (e) {
      if (mounted) _snack(context, '$e');
    }
    if (mounted) await _reload();
  }

  Future<void> _delete(MethodRecord m) async {
    try {
      final preview = await widget.library.deletionPreview(m.id);
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => _rtl(AlertDialog(
          title: const Text('حذف الأسلوب'),
          content: Text(
            'سيُحذف «${m.name}» نهائياً مع ${preview.knowledge} من معارفه '
            'المكتسبة و${preview.exams} من نتائج امتحاناته.\n\n'
            'لا تُمسّ أي ذكريات أو معارف أو تجارب مستقلة غير مرتبطة به.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('حذف نهائي',
                    style: TextStyle(color: IdriciColors.danger))),
          ],
        )),
      );
      if (ok != true) return;
      await widget.library.deleteMethod(m.id);
      if (mounted) _snack(context, 'حُذف الأسلوب ومعارفه التابعة له.');
      await _reload();
    } on MethodLibraryException catch (e) {
      if (mounted) _snack(context, e.message);
    } catch (e) {
      if (mounted) _snack(context, 'تعذّر الحذف: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return _rtl(Scaffold(
      appBar: AppBar(title: const Text('الأساليب')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _name,
                    textDirection: TextDirection.ltr,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _add(),
                    decoration: const InputDecoration(
                      hintText: 'اسم الأسلوب، مثل K-means أو CNN',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  onPressed: _adding ? null : _add,
                  child: _adding
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('إضافة'),
                ),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'حفظ الاسم وحده ليس تعلماً: «تم التعلم» تظهر فقط بعد جلب مصادر '
              'والتحقق منها وحفظ المعرفة على هاتفك.',
              style: TextStyle(color: _muted, fontSize: 12, height: 1.4),
            ),
          ),
          const SizedBox(height: 6),
          if (_loadError != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(_loadError!,
                  style: const TextStyle(color: IdriciColors.danger)),
            ),
          Expanded(
            child: _items.isEmpty
                ? const Center(
                    child: Text('لا أساليب بعد.',
                        style: TextStyle(color: _muted)))
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    itemCount: _items.length,
                    itemBuilder: (_, i) => _methodCard(_items[i]),
                  ),
          ),
        ],
      ),
    ));
  }

  Widget _methodCard(MethodRecord m) {
    final color = _statusColor(m.status);
    final retry = m.status == MethodStatus.failed ||
        (m.status == MethodStatus.added);
    final note = m.status == MethodStatus.failed
        ? (m.error ?? '')
        : (m.status == MethodStatus.added && m.waiting
            ? 'الاسم محفوظ، وسيُبحث عنه عند توفر الاتصال.'
            : (m.lastUpdateError ?? m.summaryAr));
    return Card(
      color: _surface,
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          await Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) =>
                  MethodDetailPage(library: widget.library, id: m.id)));
          if (mounted) await _reload();
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(m.name,
                        textDirection: TextDirection.ltr,
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.bold)),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: color),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (m.status == MethodStatus.researching)
                          const Padding(
                            padding: EdgeInsetsDirectional.only(end: 6),
                            child: SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2)),
                          ),
                        Text(methodStatusLabel(m.status, waiting: m.waiting),
                            style: TextStyle(color: color, fontSize: 12)),
                      ],
                    ),
                  ),
                ],
              ),
              if (note.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(note,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted, fontSize: 13)),
                ),
              const SizedBox(height: 6),
              Row(
                children: [
                  if (m.pendingClarification != null)
                    TextButton.icon(
                      onPressed: () => _clarify(m),
                      icon: const IdriciIcon(IdriciIcons.help, size: 18),
                      label: const Text('حدّد المقصود'),
                    ),
                  if (retry)
                    TextButton.icon(
                      onPressed: m.status == MethodStatus.researching
                          ? null
                          : () => _research(m.id),
                      icon: const IdriciIcon(IdriciIcons.refresh, size: 18),
                      label: Text(m.status == MethodStatus.failed
                          ? 'إعادة المحاولة'
                          : 'ابحث الآن'),
                    ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'حذف الأسلوب',
                    onPressed: m.status == MethodStatus.researching
                        ? null
                        : () => _delete(m),
                    icon: const IdriciIcon(IdriciIcons.delete,
                        color: IdriciColors.danger),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ======================================================================
// تفاصيل أسلوب: ما تعلّمه إدريسي ومراجعه وتواريخه وتقدّمه
// ======================================================================

class MethodDetailPage extends StatefulWidget {
  const MethodDetailPage({super.key, required this.library, required this.id});
  final MethodLibrary library;
  final String id;

  @override
  State<MethodDetailPage> createState() => _MethodDetailPageState();
}

class _MethodDetailPageState extends State<MethodDetailPage> {
  MethodRecord? _rec;
  String? _error;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _rec?.status == MethodStatus.researching) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list = await widget.library.load();
      final found = list.where((m) => m.id == widget.id);
      if (!mounted) return;
      setState(() {
        _rec = found.isEmpty ? null : found.first;
        _error = found.isEmpty ? 'الأسلوب غير موجود.' : null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _research() async {
    final f = widget.library.research(widget.id, refresh: true);
    await _load();
    await f;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final m = _rec;
    return _rtl(Scaffold(
      appBar: AppBar(title: Text(m?.name ?? 'تفاصيل الأسلوب')),
      body: m == null
          ? Center(child: Text(_error ?? '...'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: _children(m),
            ),
    ));
  }

  List<Widget> _children(MethodRecord m) {
    final color = _statusColor(m.status);
    final progress = MethodLibrary.progressOf(m);
    return [
      Row(
        children: [
          IdriciIcon(IdriciIcons.dot, size: 12, color: color),
          const SizedBox(width: 8),
          Text(methodStatusLabel(m.status, waiting: m.waiting),
              style: TextStyle(
                  color: color, fontWeight: FontWeight.bold, fontSize: 16)),
        ],
      ),
      if (m.error != null) _note(m.error!, IdriciColors.danger),
      if (m.lastUpdateError != null)
        _note('آخر تحديث لم ينجح: ${m.lastUpdateError}', IdriciColors.warn),
      if (m.waiting)
        _note('الاسم محفوظ ولم يُفقد؛ سيُبحث عنه عند توفر الاتصال.',
            IdriciColors.warn),
      const SizedBox(height: 8),
      _kv('تاريخ الإضافة', _dateText(m.addedAt)),
      _kv('آخر بحث ناجح', _dateText(m.researchedAt)),
      _kv('آخر تحديث للسجل', _dateText(m.updatedAt)),
      _kv('التحقق', _verificationText(m.verificationLevel)),
      if (m.recognition != null)
        _kv('الاسم المعتمد',
            (m.recognition!['canonical_name'] ?? '').toString()),
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 4),
        child: Text(
          'التحقق يعني: وصل المصدر فعلاً وذكر الأسلوب، وكل قسم محفوظ مربوط '
          'بمصدر مجلوب. لا يضمن صحة كل معلومة؛ راجع المصادر أدناه.',
          style: TextStyle(color: _muted, fontSize: 12, height: 1.4),
        ),
      ),
      Wrap(
        spacing: 8,
        children: [
          FilledButton.icon(
            onPressed:
                m.status == MethodStatus.researching ? null : _research,
            icon: const IdriciIcon(IdriciIcons.refresh),
            label: Text(m.hasKnowledge
                ? 'تحديث المعرفة'
                : (m.status == MethodStatus.failed ? 'إعادة المحاولة' : 'ابحث الآن')),
          ),
        ],
      ),
      if (m.explanations.isNotEmpty)
        _kv('الشروح المحفوظة للاستخدام دون إنترنت', m.explanations.keys
            .map((k) => methodLanguages[k] ?? k)
            .join('، ')),
      if (m.summaryAr.isNotEmpty) ...[
        _title('ملخص'),
        Text(m.summaryAr, style: const TextStyle(height: 1.6)),
      ],
      if (m.exams.isNotEmpty) ...[
        _title('التقدم في الامتحانات'),
        _kv('عدد الامتحانات', '${progress['count']}'),
        _kv('آخر علامة', _pct(progress['last'])),
        _kv('المتوسط', _pct(progress['average'])),
        if ((progress['weaknesses'] as List).isNotEmpty)
          _kv('نقاط الضعف المتكررة', (progress['weaknesses'] as List).join('، ')),
        for (final e in m.exams.reversed.take(8))
          Text(
            '• ${_dateText(DateTime.tryParse('${e['at']}'))} — المستوى '
            '${_levelName(e['level'])} — ${_pct(e['percent'])}',
            style: const TextStyle(color: _muted, fontSize: 13),
          ),
      ],
      if (m.pack != null) ...[
        _title('ما تعلّمه إدريسي'),
        for (final s in (m.pack!['sections'] as List? ?? const []))
          if (s is Map) _packSection(Map<String, dynamic>.from(s), m),
      ],
      if (m.sources.isNotEmpty) ...[
        _title('المصادر المجلوبة'),
        for (final s in m.sources) _sourceTile(s),
      ],
      if (m.references.isNotEmpty) ...[
        _title('مراجع علمية (Crossref)'),
        for (final s in m.references) _sourceTile(s),
      ],
      if (m.reviewRefs.isNotEmpty) ...[
        _title('مراجع للمراجعة فقط (غير مُتحقَّق منها)'),
        const Text(
          'فيديو أو امتحان أو رابط لم يُقرأ نصه؛ للاطلاع وفهم الأسلوب والمستوى '
          'ولا تُبنى عليه المعرفة، ولا تُنسب أسئلة مولَّدة إليه.',
          style: TextStyle(color: _muted, fontSize: 12),
        ),
        for (final s in m.reviewRefs) _sourceTile(s),
      ],
      const SizedBox(height: 24),
    ];
  }

  Widget _packSection(Map<String, dynamic> s, MethodRecord m) {
    final key = '${s['key']}';
    final body = MethodLibrary.sectionText(
        s, [for (final x in m.sources) Map<String, dynamic>.from(x)]);
    return Card(
      color: _surface,
      child: ExpansionTile(
        title: Text(methodSectionTitles[key] ?? key,
            style: const TextStyle(fontSize: 15)),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(body, style: const TextStyle(height: 1.6)),
          for (final d in (s['diagrams'] as List? ?? const []))
            if (d is Map)
              MethodDiagram(spec: Map<String, dynamic>.from(d)),
        ],
      ),
    );
  }

  Widget _sourceTile(Map<String, dynamic> s) {
    final doi = '${s['doi'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${s['id'] ?? ''} · ${_kindName(s)} — ${s['title']}',
              style: const TextStyle(fontWeight: FontWeight.w600)),
          SelectableText('${s['url']}',
              textDirection: TextDirection.ltr,
              style: const TextStyle(color: IdriciColors.accentDeep, fontSize: 12)),
          Text(
            'جُلب: ${_dateText(DateTime.tryParse('${s['retrieved_at']}'))}'
            '${doi.isEmpty ? '' : ' · DOI: $doi'}'
            '${'${s['published'] ?? ''}'.isEmpty ? '' : ' · ${s['published']}'}',
            style: const TextStyle(color: _muted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  static const _kindNames = {
    'course_notes': 'مقرر',
    'lecture_slides': 'شرائح محاضرة',
    'pdf': 'ملف PDF',
    'textbook': 'كتاب',
    'paper': 'ورقة',
    'transcript': 'ترجمة من المستخدم',
    'video_ref': 'فيديو مرجعي',
    'exam_ref': 'امتحان مرجعي',
  };

  /// نوع المصدر للعرض؛ يرجع إلى اسم المزود للمصادر القديمة بلا نوع.
  static String _kindName(Map<String, dynamic> s) =>
      _kindNames['${s['kind'] ?? s['type']}'] ?? '${s['provider']}';

  static String _verificationText(String level) {
    switch (level) {
      case 'strong':
        return 'مصدران نصيان مستقلان فأكثر';
      case 'single':
        return 'مصدر نصي واحد فقط (يُنصح بالتحديث)';
      default:
        return 'لا شيء بعد';
    }
  }

  static String _pct(Object? v) =>
      v is num ? '${v.toStringAsFixed(1)} / 100' : '—';

  static String _levelName(Object? v) {
    final n = v is num ? v.toInt() : 0;
    return n >= 1 && n <= 6 ? methodLevelNames[n - 1] : '$v';
  }

  Widget _title(String t) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 6),
        child: Text(t,
            style: const TextStyle(
                color: IdriciColors.accentDeep, fontWeight: FontWeight.bold, fontSize: 15)),
      );

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$k: ', style: const TextStyle(color: _muted)),
            Expanded(child: Text(v)),
          ],
        ),
      );

  Widget _note(String t, Color c) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(t, style: TextStyle(color: c, height: 1.4)),
      );
}

// ======================================================================
// اختيار أسلوب + لغة (+ مستوى للامتحان)
// ======================================================================

enum MethodSetupMode { explain, exam }

class MethodSetupPage extends StatefulWidget {
  const MethodSetupPage({super.key, required this.library, required this.mode});
  final MethodLibrary library;
  final MethodSetupMode mode;

  @override
  State<MethodSetupPage> createState() => _MethodSetupPageState();
}

class _MethodSetupPageState extends State<MethodSetupPage> {
  List<MethodRecord> _items = const [];
  String? _error;
  String? _methodId;
  String? _lang;
  int _level = 2;

  bool get _isExam => widget.mode == MethodSetupMode.exam;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final list = await widget.library.load();
      if (mounted) setState(() => _items = list);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _start() {
    final id = _methodId;
    final lang = _lang;
    if (id == null || lang == null) return;
    final page = _isExam
        ? ExamPage(library: widget.library, id: id, lang: lang, level: _level)
        : ExplainPage(library: widget.library, id: id, lang: lang);
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    final usable = _items.where((m) => m.hasKnowledge).toList();
    final unusable = _items.where((m) => !m.hasKnowledge).toList();
    return _rtl(Scaffold(
      appBar: AppBar(title: Text(_isExam ? 'امتحنّي' : 'اشرح لي')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_error != null)
            Text(_error!, style: const TextStyle(color: IdriciColors.danger)),
          const Text('1) اختر الأسلوب',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (usable.isEmpty)
            const Text(
              'لا توجد أساليب متعلَّمة بعد. أضف أسلوباً من «الأساليب» وانتظر '
              'أن تصبح حالته «تم التعلم» أو «جاهز».',
              style: TextStyle(color: _muted, height: 1.5),
            ),
          for (final m in usable)
            Card(
              color: _surface,
              child: RadioListTile<String>(
                value: m.id,
                groupValue: _methodId,
                onChanged: (v) => setState(() => _methodId = v),
                activeColor: _accent,
                title: Text(m.name, textDirection: TextDirection.ltr),
                subtitle: Text(methodStatusLabel(m.status),
                    style: TextStyle(color: _statusColor(m.status))),
              ),
            ),
          if (unusable.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'غير متاحة بعد (لم يُتعلَّم منها شيء): '
                '${unusable.map((m) => m.name).join('، ')}',
                style: const TextStyle(color: _muted, fontSize: 12),
              ),
            ),
          const SizedBox(height: 18),
          Text(_isExam ? '2) اختر لغة الامتحان' : '2) اختر اللغة',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final e in methodLanguages.entries)
                ChoiceChip(
                  label: Text(e.value),
                  selected: _lang == e.key,
                  onSelected: (_) => setState(() => _lang = e.key),
                ),
            ],
          ),
          if (_isExam) ...[
            const SizedBox(height: 18),
            const Text('3) اختر المستوى',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (var i = 0; i < methodLevelNames.length; i++)
                  ChoiceChip(
                    label: Text('${i + 1}. ${methodLevelNames[i]}'),
                    selected: _level == i + 1,
                    onSelected: (_) => setState(() => _level = i + 1),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: (_methodId != null && _lang != null) ? _start : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(_isExam ? 'ابدأ الامتحان' : 'اعرض الشرح'),
            ),
          ),
        ],
      ),
    ));
  }
}

// ======================================================================
// اشرح لي: صفحة تعليم مستقلة (بلا أفاتار)
// ======================================================================

class ExplainPage extends StatefulWidget {
  const ExplainPage(
      {super.key, required this.library, required this.id, required this.lang});
  final MethodLibrary library;
  final String id;
  final String lang;

  @override
  State<ExplainPage> createState() => _ExplainPageState();
}

class _ExplainPageState extends State<ExplainPage> {
  MethodRecord? _rec;
  List<Map<String, dynamic>> _sections = const [];
  bool _loading = true;
  bool _deepening = false;
  String? _error;
  bool _fromCache = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool refresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.library.load();
      final rec = list.firstWhere((m) => m.id == widget.id);
      _rec = rec;
      _fromCache = !refresh && widget.library.cachedExplanation(rec, widget.lang) != null;
      final sections =
          await widget.library.explain(widget.id, widget.lang, refresh: refresh);
      if (!mounted) return;
      setState(() => _sections = sections);
    } on MethodLibraryException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> get _deepDives => [
        for (final d in (_rec?.deepDives ?? const <Map<String, dynamic>>[]))
          if (d['lang'] == widget.lang) d,
      ];

  Future<void> _pickFocus() async {
    final focus = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _rtl(_FocusSheet(
        titles: [
          for (final s in _sections)
            if ('${s['title'] ?? ''}'.isNotEmpty) '${s['title']}',
        ],
      )),
    );
    if (focus == null || focus.trim().isEmpty || !mounted) return;
    setState(() => _deepening = true);
    try {
      await widget.library.deepen(widget.id, widget.lang, focus);
      final list = await widget.library.load();
      if (mounted) setState(() => _rec = list.firstWhere((m) => m.id == widget.id));
    } on MethodLibraryException catch (e) {
      if (mounted) _snack(context, e.message);
    } catch (e) {
      if (mounted) _snack(context, '$e');
    } finally {
      if (mounted) setState(() => _deepening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = _rec?.name ?? '';
    return _rtl(Scaffold(
      appBar: AppBar(
        title: Text('شرح $name', textDirection: TextDirection.rtl),
        actions: [
          if (!_loading && _error == null)
            IconButton(
              tooltip: 'إعادة توليد الشرح (يحتاج إنترنت)',
              onPressed: () => _load(refresh: true),
              icon: const IdriciIcon(IdriciIcons.refresh),
            ),
        ],
      ),
      floatingActionButton: (_loading || _error != null)
          ? null
          : FloatingActionButton.extended(
              onPressed: _deepening ? null : _pickFocus,
              icon: _deepening
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const IdriciIcon(IdriciIcons.zoomIn),
              label: const Text('تعمّق أكثر'),
            ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(height: 1.5)),
                        const SizedBox(height: 12),
                        FilledButton(
                            onPressed: _load, child: const Text('إعادة المحاولة')),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                  children: [
                    Text(
                      '${_fromCache ? 'شرح محفوظ على هاتفك (يعمل دون إنترنت)' : 'تم توليد الشرح وحفظه على هاتفك'}'
                      ' — ${methodLanguages[widget.lang]}',
                      style: const TextStyle(color: _muted, fontSize: 12),
                    ),
                    const SizedBox(height: 8),
                    for (final s in _sections) ExplainSectionCard(section: s),
                    if (_deepDives.isNotEmpty) ...[
                      const Padding(
                        padding: EdgeInsets.only(top: 16, bottom: 6),
                        child: Text('تعمّق أكثر',
                            style: TextStyle(
                                color: _accent,
                                fontWeight: FontWeight.bold,
                                fontSize: 16)),
                      ),
                      for (final d in _deepDives) ...[
                        Text('النقطة: ${d['focus']}',
                            style: const TextStyle(color: _muted)),
                        for (final s in (d['sections'] as List? ?? const []))
                          if (s is Map)
                            ExplainSectionCard(
                                section: Map<String, dynamic>.from(s)),
                      ],
                    ],
                  ],
                ),
    ));
  }
}

class _FocusSheet extends StatefulWidget {
  const _FocusSheet({required this.titles});
  final List<String> titles;

  @override
  State<_FocusSheet> createState() => _FocusSheetState();
}

class _FocusSheetState extends State<_FocusSheet> {
  final TextEditingController _custom = TextEditingController();

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
          left: 16,
          right: 16,
          top: 16),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('اختر نقطة للتعمّق فيها',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 8),
            for (final t in widget.titles)
              ListTile(
                dense: true,
                title: Text(t),
                trailing: const IdriciIcon(IdriciIcons.back),
                onTap: () => Navigator.pop(context, t),
              ),
            const Divider(),
            TextField(
              controller: _custom,
              decoration: const InputDecoration(
                hintText: 'أو اكتب نقطة محددة (مثل: اختيار k)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton(
                onPressed: () => Navigator.pop(context, _custom.text),
                child: const Text('تعمّق'),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

/// بطاقة قسم شرح: النص والمعادلات والأمثلة والرسومات وشارة التوثيق.
class ExplainSectionCard extends StatelessWidget {
  const ExplainSectionCard({super.key, required this.section});
  final Map<String, dynamic> section;

  @override
  Widget build(BuildContext context) {
    final grounded = section['grounded'] == true;
    final equations = [
      for (final e in (section['equations'] as List? ?? const []))
        if (e is Map) e,
    ];
    final examples = [
      for (final e in (section['examples'] as List? ?? const [])) '$e',
    ];
    final diagrams = [
      for (final d in (section['diagrams'] as List? ?? const []))
        if (d is Map) Map<String, dynamic>.from(d),
    ];
    return Card(
      color: _surface,
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('${section['title'] ?? ''}',
                      style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: _accent)),
                ),
                Text(
                  grounded ? 'من المصادر' : 'إضافة من معرفة النموذج — غير موثّقة',
                  style: TextStyle(
                      fontSize: 11,
                      color: grounded ? IdriciColors.ok : IdriciColors.warn),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SelectableText('${section['body'] ?? ''}',
                style: const TextStyle(height: 1.7, fontSize: 15)),
            for (final e in equations)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: IdriciColors.sunken,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if ('${e['name'] ?? ''}'.isNotEmpty)
                      Text('${e['name']}', style: const TextStyle(color: _muted)),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SelectableText('${e['expr']}',
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 15)),
                    ),
                    if ('${e['note'] ?? ''}'.isNotEmpty)
                      Text('${e['note']}',
                          style: const TextStyle(color: _muted, fontSize: 12)),
                  ],
                ),
              ),
            for (final d in diagrams) MethodDiagram(spec: d),
            if (examples.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text('أمثلة تطبيقية',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              for (final ex in examples)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: SelectableText('• $ex', style: const TextStyle(height: 1.6)),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

// ======================================================================
// امتحنّي
// ======================================================================

class ExamPage extends StatefulWidget {
  const ExamPage({
    super.key,
    required this.library,
    required this.id,
    required this.lang,
    required this.level,
  });
  final MethodLibrary library;
  final String id;
  final String lang;
  final int level;

  @override
  State<ExamPage> createState() => _ExamPageState();
}

class _ExamPageState extends State<ExamPage> {
  late int _level = widget.level;
  String _methodName = '';
  Map<String, dynamic>? _exam;
  Map<String, dynamic>? _grading;
  final Map<String, TextEditingController> _answers = {};
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadExam(_level));
  }

  @override
  void dispose() {
    for (final c in _answers.values) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _dirty =>
      _grading == null && _answers.values.any((c) => c.text.trim().isNotEmpty);

  Future<void> _loadExam(int level) async {
    setState(() {
      _loading = true;
      _error = null;
      _grading = null;
      _exam = null;
      _level = level;
    });
    for (final c in _answers.values) {
      c.dispose();
    }
    _answers.clear();
    try {
      final list = await widget.library.load();
      _methodName = list.firstWhere((m) => m.id == widget.id).name;
      final exam = await widget.library.newExam(widget.id, widget.lang, level);
      for (final q in (exam['questions'] as List)) {
        if (q is Map) _answers['${q['id']}'] = TextEditingController();
      }
      if (mounted) setState(() => _exam = exam);
    } on MethodLibraryException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _submit() async {
    final exam = _exam;
    if (exam == null || _submitting) return;
    final answers = <String, String>{
      for (final e in _answers.entries) e.key: e.value.text.trim(),
    };
    final empty = answers.values.where((v) => v.isEmpty).length;
    if (empty > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => _rtl(AlertDialog(
          title: const Text('إرسال للتصحيح'),
          content: Text('$empty سؤال بلا إجابة وسيأخذ صفراً. هل تتابع؟'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('رجوع')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('أرسل')),
          ],
        )),
      );
      if (ok != true) return;
    }
    setState(() => _submitting = true);
    try {
      final result = await widget.library.gradeExam(
          id: widget.id, exam: exam, answers: answers, lang: widget.lang);
      if (!mounted) return;
      setState(() => _grading = result.grading);
      if (result.warning != null) _snack(context, result.warning!);
    } on MethodLibraryException catch (e) {
      if (mounted) _snack(context, e.message);
    } catch (e) {
      if (mounted) _snack(context, 'تعذّر التصحيح: $e');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<bool> _confirmLeave() async {
    if (!_dirty) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => _rtl(AlertDialog(
        title: const Text('مغادرة الامتحان'),
        content: const Text('إجاباتك لم تُصحَّح بعد وستضيع. هل تغادر؟'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('ابقَ')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('غادر')),
        ],
      )),
    );
    return ok == true;
  }

  Future<void> _go(int level) async {
    if (await _confirmLeave()) await _loadExam(level);
  }

  @override
  Widget build(BuildContext context) {
    return _rtl(PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('امتحان $_methodName — ${methodLevelNames[_level - 1]}'),
        ),
        body: _loading
            ? const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('يُحضَّر الامتحان من المعرفة المكتسبة...'),
                  ],
                ),
              )
            : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(height: 1.5)),
                          const SizedBox(height: 12),
                          FilledButton(
                              onPressed: () => _loadExam(_level),
                              child: const Text('إعادة المحاولة')),
                        ],
                      ),
                    ),
                  )
                : _body(),
      ),
    ));
  }

  Widget _body() {
    final exam = _exam!;
    final grading = _grading;
    final questions = [
      for (final q in (exam['questions'] as List))
        if (q is Map) Map<String, dynamic>.from(q),
    ];
    final grades = <String, Map<String, dynamic>>{
      if (grading != null)
        for (final g in (grading['grades'] as List? ?? const []))
          if (g is Map) '${g['id']}': Map<String, dynamic>.from(g),
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: IdriciColors.warn.withOpacity(0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text('${exam['disclaimer'] ?? ''}',
              style: const TextStyle(fontSize: 12, height: 1.4)),
        ),
        if ('${exam['title'] ?? ''}'.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text('${exam['title']}',
                style: const TextStyle(
                    fontSize: 17, fontWeight: FontWeight.bold)),
          ),
        if (grading != null) _resultHeader(grading),
        for (var i = 0; i < questions.length; i++)
          _questionCard(i + 1, questions[i], grades['${questions[i]['id']}']),
        const SizedBox(height: 12),
        if (grading == null)
          FilledButton(
            onPressed: _submitting ? null : _submit,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: _submitting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('إرسال للتصحيح'),
            ),
          )
        else
          _navButtons(),
      ],
    );
  }

  Widget _resultHeader(Map<String, dynamic> g) {
    final percent = (g['percent'] as num?)?.toDouble() ?? 0;
    final weaknesses = [for (final w in (g['weaknesses'] as List? ?? const [])) '$w'];
    final color = percent >= 70
        ? _accent
        : (percent >= 40 ? IdriciColors.warn : IdriciColors.danger);
    return Card(
      color: _surface,
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('العلامة: ${percent.toStringAsFixed(1)} / 100',
                style: TextStyle(
                    color: color, fontSize: 20, fontWeight: FontWeight.bold)),
            if ('${g['summary'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SelectableText('${g['summary']}',
                    style: const TextStyle(height: 1.6)),
              ),
            if (weaknesses.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('نقاط الضعف: ${weaknesses.join('، ')}',
                    style: const TextStyle(color: IdriciColors.warn)),
              ),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('سُجّلت العلامة والتقدم ونقاط الضعف في «سجل التعلم».',
                  style: TextStyle(color: _muted, fontSize: 12)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _questionCard(int n, Map<String, dynamic> q, Map<String, dynamic>? g) {
    final id = '${q['id']}';
    final data = '${q['data'] ?? ''}';
    return Card(
      color: _surface,
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'س$n · ${_questionTypeNames[q['type']] ?? q['type']} · '
              '${q['points']} نقطة',
              style: const TextStyle(color: IdriciColors.accentDeep, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            SelectableText('${q['prompt']}',
                style: const TextStyle(height: 1.7, fontSize: 15)),
            if (data.isNotEmpty)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                    color: IdriciColors.sunken,
                    borderRadius: BorderRadius.circular(8)),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SelectableText(data,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontFamily: 'monospace')),
                ),
              ),
            const SizedBox(height: 10),
            TextField(
              controller: _answers[id],
              enabled: g == null,
              minLines: 4,
              maxLines: 14,
              decoration: const InputDecoration(
                hintText: 'اكتب إجابتك مع خطوات الحل والتبرير',
                border: OutlineInputBorder(),
              ),
            ),
            if (g != null) _gradeBlock(g),
          ],
        ),
      ),
    );
  }

  Widget _gradeBlock(Map<String, dynamic> g) {
    final errors = [for (final e in (g['errors'] as List? ?? const [])) '$e'];
    final skipped = g['skipped'] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 24),
        Text('العلامة: ${g['score']} / ${g['max']}',
            style: const TextStyle(fontWeight: FontWeight.bold)),
        if (!skipped)
          Text('تقييم خطوات التفكير: ${g['reasoning']} / ${g['reasoning_max']}',
              style: const TextStyle(color: _muted)),
        if (skipped)
          const Text('لم تُجب عن هذا السؤال.',
              style: TextStyle(color: IdriciColors.warn)),
        if (errors.isNotEmpty) ...[
          const SizedBox(height: 6),
          const Text('الأخطاء:',
              style: TextStyle(color: IdriciColors.danger)),
          for (final e in errors) SelectableText('• $e'),
        ],
        if ('${g['feedback'] ?? ''}'.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: SelectableText('${g['feedback']}',
                style: const TextStyle(height: 1.6)),
          ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('الحل النموذجي'),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText('${g['model_answer']}',
                style: const TextStyle(height: 1.6)),
          ],
        ),
      ],
    );
  }

  Widget _navButtons() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: () => Navigator.of(context).pop(),
          icon: const IdriciIcon(IdriciIcons.arrowRight),
          label: const Text('العودة'),
        ),
        FilledButton.icon(
          onPressed: () => _go(_level),
          icon: const IdriciIcon(IdriciIcons.skipPrevious),
          label: const Text('التالي'),
        ),
        FilledButton.tonalIcon(
          onPressed: _level >= 6 ? null : () => _go(_level + 1),
          icon: const IdriciIcon(IdriciIcons.trendUp),
          label: const Text('ارفع الدرجة'),
        ),
        FilledButton.tonalIcon(
          onPressed: _level <= 1 ? null : () => _go(_level - 1),
          icon: const IdriciIcon(IdriciIcons.trendDown),
          label: const Text('أنقص الدرجة'),
        ),
      ],
    );
  }
}

// ======================================================================
// الرسومات: مواصفات JSON تحقّق منها الخادم (flow / scatter / curve / bars)
// ======================================================================

const List<Color> _seriesColors = [
  IdriciColors.accent,
  Color(0xFF1F6FD1),
  Color(0xFF1B7F4F),
  Color(0xFF8E44AD),
  Color(0xFFC62828),
  Color(0xFFA8780A),
];

class MethodDiagram extends StatelessWidget {
  const MethodDiagram({super.key, required this.spec});
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final type = '${spec['type']}';
    final title = '${spec['title'] ?? ''}';
    Widget body;
    if (type == 'flow') {
      final nodes = [for (final n in (spec['nodes'] as List? ?? const [])) '$n'];
      body = Column(
        children: [
          for (var i = 0; i < nodes.length; i++) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _accent.withOpacity(0.12),
                border: Border.all(color: _accent),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('${i + 1}. ${nodes[i]}', textAlign: TextAlign.center),
            ),
            if (i < nodes.length - 1)
              const IdriciIcon(IdriciIcons.arrowDown, size: 18, color: _muted),
          ],
        ],
      );
    } else if (type == 'scatter' || type == 'curve' || type == 'bars') {
      final names = type == 'bars'
          ? const <String>[]
          : [
              for (final s in (spec['series'] as List? ?? const []))
                if (s is Map) '${s['name'] ?? ''}',
            ];
      body = Column(
        children: [
          SizedBox(
            height: 200,
            width: double.infinity,
            child: CustomPaint(painter: _ChartPainter(spec)),
          ),
          if (names.any((n) => n.isNotEmpty))
            Wrap(
              spacing: 12,
              children: [
                for (var i = 0; i < names.length; i++)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    IdriciIcon(IdriciIcons.dot,
                        size: 10, color: _seriesColors[i % _seriesColors.length]),
                    const SizedBox(width: 4),
                    Text(names[i], style: const TextStyle(fontSize: 12)),
                  ]),
              ],
            ),
        ],
      );
    } else {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: IdriciColors.sunken,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(title,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 13)),
            ),
          body,
        ],
      ),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.spec);
  final Map<String, dynamic> spec;

  void _label(Canvas canvas, String text, Offset at, {bool centered = false}) {
    final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: const TextStyle(color: IdriciColors.textDim, fontSize: 10)),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 80);
    tp.paint(canvas, centered ? at - Offset(tp.width / 2, 0) : at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    const left = 34.0, bottom = 22.0, top = 6.0, right = 8.0;
    final plot = Rect.fromLTRB(left, top, size.width - right, size.height - bottom);
    final axis = Paint()
      ..color = IdriciColors.textFaint
      ..strokeWidth = 1;
    canvas.drawLine(plot.bottomLeft, plot.bottomRight, axis);
    canvas.drawLine(plot.bottomLeft, plot.topLeft, axis);

    if (spec['type'] == 'bars') {
      final labels = [for (final l in (spec['labels'] as List? ?? const [])) '$l'];
      final values = [
        for (final v in (spec['values'] as List? ?? const [])) (v as num).toDouble(),
      ];
      if (values.isEmpty) return;
      final maxV = values.reduce(math.max);
      final minV = math.min(0.0, values.reduce(math.min));
      final span = (maxV - minV) == 0 ? 1.0 : (maxV - minV);
      final w = plot.width / values.length;
      for (var i = 0; i < values.length; i++) {
        final h = (values[i] - minV) / span * plot.height;
        final r = Rect.fromLTWH(plot.left + i * w + w * 0.15,
            plot.bottom - h, w * 0.7, h);
        canvas.drawRect(
            r, Paint()..color = _seriesColors[i % _seriesColors.length]);
        if (i < labels.length) {
          _label(canvas, labels[i],
              Offset(plot.left + i * w + w / 2, plot.bottom + 4),
              centered: true);
        }
      }
      _label(canvas, maxV.toStringAsFixed(1), Offset(0, plot.top));
      return;
    }

    final series = [
      for (final s in (spec['series'] as List? ?? const []))
        if (s is Map) s,
    ];
    final all = <Offset>[];
    for (final s in series) {
      for (final p in (s['points'] as List? ?? const [])) {
        if (p is List && p.length >= 2) {
          all.add(Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()));
        }
      }
    }
    if (all.isEmpty) return;
    var minX = all.map((p) => p.dx).reduce(math.min);
    var maxX = all.map((p) => p.dx).reduce(math.max);
    var minY = all.map((p) => p.dy).reduce(math.min);
    var maxY = all.map((p) => p.dy).reduce(math.max);
    if (maxX == minX) {
      maxX += 1;
      minX -= 1;
    }
    if (maxY == minY) {
      maxY += 1;
      minY -= 1;
    }
    Offset map(Offset p) => Offset(
          plot.left + (p.dx - minX) / (maxX - minX) * plot.width,
          plot.bottom - (p.dy - minY) / (maxY - minY) * plot.height,
        );

    for (var i = 0; i < series.length; i++) {
      final color = _seriesColors[i % _seriesColors.length];
      final pts = <Offset>[
        for (final p in (series[i]['points'] as List? ?? const []))
          if (p is List && p.length >= 2)
            map(Offset((p[0] as num).toDouble(), (p[1] as num).toDouble())),
      ];
      if (spec['type'] == 'curve' && pts.length > 1) {
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        for (final p in pts.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(
            path,
            Paint()
              ..color = color
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2);
      } else {
        for (final p in pts) {
          canvas.drawCircle(p, 3.2, Paint()..color = color);
        }
      }
    }
    _label(canvas, minX.toStringAsFixed(1), Offset(plot.left, plot.bottom + 4),
        centered: true);
    _label(canvas, maxX.toStringAsFixed(1), Offset(plot.right, plot.bottom + 4),
        centered: true);
    _label(canvas, maxY.toStringAsFixed(1), Offset(0, plot.top));
    _label(canvas, minY.toStringAsFixed(1), Offset(0, plot.bottom - 12));
    final xl = '${spec['x_label'] ?? ''}';
    final yl = '${spec['y_label'] ?? ''}';
    if (xl.isNotEmpty) {
      _label(canvas, xl, Offset(plot.center.dx, plot.bottom + 10), centered: true);
    }
    if (yl.isNotEmpty) _label(canvas, yl, Offset(0, plot.center.dy));
  }

  @override
  bool shouldRepaint(covariant _ChartPainter old) => old.spec != spec;
}
