import 'package:flutter/material.dart';
import 'learning/learning_hub.dart';
import 'learning_log_reader.dart';

/// لوحة حصيلة التعلم: تعرض ما اكتسبه العقل فعلياً من المعرفة والتجارب
/// والمهارات والذكريات، ومصادر التعلم، وتوزيع المعرفة، ونتائج التقييم
/// والتدريب، دون إنشاء قاعدة بيانات أو مكتبة جديدة مكررة.
///
/// كل البيانات تُقرأ من المستودعات والقارئين الموجودين بالفعل فوق قاعدة
/// العقل المشتركة؛ لا كتابة ولا جدول جديد ولا نظام موازٍ.
class LearningOutcomesDashboard extends StatefulWidget {
  const LearningOutcomesDashboard({super.key, required this.hub});

  final LearningHub hub;

  @override
  State<LearningOutcomesDashboard> createState() =>
      _LearningOutcomesDashboardState();
}

class _LearningOutcomesDashboardState
    extends State<LearningOutcomesDashboard> {
  LearningStats? _stats;
  LearningLogSnapshot? _log;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final stats = await widget.hub.stats();
      final log = await widget.hub.loadLearningLog();
      if (!mounted) return;
      setState(() {
        _stats = stats;
        _log = log;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('حصيلة التعلم'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text('تعذّر تحميل الحصيلة: $_error'))
              : _buildContent(),
    );
  }

  Widget _buildContent() {
    final stats = _stats!;
    final events = _log?.events ?? const <LearningEvent>[];
    final recent = events.take(10).toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // بطاقة الإحصائيات الإجمالية
          _StatCard(
            title: 'إحصائيات التعلم',
            items: [
              _StatItem(
                label: 'إجمالي الأحداث',
                value: '${stats.totalEvents}',
              ),
              _StatItem(
                label: 'معرفة جديدة',
                value: '${stats.newInfo}',
              ),
              _StatItem(
                label: 'تصحيحات معرفة',
                value: '${stats.corrections}',
              ),
              _StatItem(
                label: 'تجارب',
                value: '${stats.experiences}',
              ),
              _StatItem(
                label: 'مهارات جديدة',
                value: '${stats.newSkills}',
              ),
              _StatItem(
                label: 'تحديثات مهارات',
                value: '${stats.skillUpdates}',
              ),
              _StatItem(
                label: 'مؤجلة بانتظار المزامنة',
                value: '${stats.deferredPending}',
              ),
              _StatItem(
                label: 'التعلم التلقائي',
                value: stats.autoLearnEnabled ? 'مفعل' : 'معطل',
                active: stats.autoLearnEnabled,
              ),
            ],
          ),
          const SizedBox(height: 16),

          // توزيع التعلم حسب المصدر والنوع
          _SectionTitle(title: 'توزيع التعلم حسب النوع'),
          _DistributionRow(
            items: [
              _DistItem(
                label: 'معلومة جديدة',
                value: stats.newInfo,
                color: Colors.blue,
              ),
              _DistItem(
                label: 'تصحيح معرفة',
                value: stats.corrections,
                color: Colors.orange,
              ),
              _DistItem(
                label: 'تجربة',
                value: stats.experiences,
                color: Colors.green,
              ),
              _DistItem(
                label: 'مهارة جديدة',
                value: stats.newSkills,
                color: Colors.purple,
              ),
              _DistItem(
                label: 'تحديث مهارة',
                value: stats.skillUpdates,
                color: Colors.teal,
              ),
            ],
          ),
          const SizedBox(height: 16),

          // مصادر التعلم
          _SectionTitle(title: 'مصادر التعلم'),
          _SourceCard(
            items: [
              _SourceItem(
                label: 'الحوار مع النموذج',
                count: stats.newInfo + stats.corrections,
              ),
              _SourceItem(
                label: 'التجارب المنفذة',
                count: stats.experiences,
              ),
              _SourceItem(
                label: 'المهارات المستخلصة',
                count: stats.newSkills,
              ),
            ],
          ),
          const SizedBox(height: 16),

          // أحدث الأحداث
          _SectionTitle(title: 'أحدث أحداث التعلم'),
          if (recent.isEmpty)
            const Center(child: Text('لا توجد أحداث تعلم بعد.'))
          else
            ...recent.map((e) => _LearningEventTile(event: e)),

          const SizedBox(height: 16),

          if (stats.truncated)
            const _HintCard(
              text: 'يتم عرض أحدث الأحداث فقط؛ توجد أحداث أقدم لم تُعرض بعد.',
            ),
        ],
      ),
    );
  }
}

/// بطاقة إحصائية واحدة.
class _StatCard extends StatelessWidget {
  const _StatCard({required this.title, required this.items});

  final String title;
  final List<_StatItem> items;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: items,
            ),
          ],
        ),
      ),
    );
  }
}

/// عنصر إحصائي واحد.
class _StatItem extends StatelessWidget {
  const _StatItem({
    required this.label,
    required this.value,
    this.active = false,
  });

  final String label;
  final String value;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Colors.grey[600],
              ),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.bold,
                color: active ? Colors.green : null,
              ),
        ),
      ],
    );
  }
}

/// عنوان قسم.
class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: Colors.grey[800],
            ),
      ),
    );
  }
}

/// صف توزيع التعلم.
class _DistributionRow extends StatelessWidget {
  const _DistributionRow({required this.items});

  final List<_DistItem> items;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: items
          .expand(
            (i) => [
              Expanded(child: _DistTile(item: i)),
              if (items.last != i) const VerticalDivider(width: 1),
            ],
          )
          .toList(),
    );
  }
}

/// عنصر توزيع واحد.
class _DistItem {
  const _DistItem({
    required this.label,
    required this.value,
    this.color,
  });

  final String label;
  final int value;
  final Color? color;
}

/// بلاطة توزيع واحدة.
class _DistTile extends StatelessWidget {
  const _DistTile({required this.item});

  final _DistItem item;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          item.value.toString(),
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
                color: item.color,
              ),
        ),
        const SizedBox(height: 4),
        Text(
          item.label,
          style: Theme.of(context).textTheme.bodySmall,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

/// بطاقة مصادر التعلم.
class _SourceCard extends StatelessWidget {
  const _SourceCard({required this.items});

  final List<_SourceItem> items;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'مصادر التعلم',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 12),
            ...items.map((i) => _SourceRow(item: i)),
          ],
        ),
      ),
    );
  }
}

/// عنصر مصدر واحد.
class _SourceItem {
  const _SourceItem({
    required this.label,
    required this.count,
  });

  final String label;
  final int count;
}

/// صف مصدر واحد.
class _SourceRow extends StatelessWidget {
  const _SourceRow({required this.item});

  final _SourceItem item;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(item.label)),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.blue[50],
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '${item.count}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }
}

/// بطاقة تنبيه.
class _HintCard extends StatelessWidget {
  const _HintCard({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Colors.amber[50],
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const Icon(
              Icons.info_outline,
              color: Colors.amber,
              size: 20,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// بلاطة حدث تعلم واحد.
class _LearningEventTile extends StatelessWidget {
  const _LearningEventTile({required this.event});

  final LearningEvent event;

  String _kindLabel(LearningEventKind kind) {
    switch (kind) {
      case LearningEventKind.newInfo:
        return 'معلومة جديدة';
      case LearningEventKind.correction:
        return 'تصحيح معرفة';
      case LearningEventKind.experience:
        return 'تجربة';
      case LearningEventKind.newSkill:
        return 'مهارة جديدة';
      case LearningEventKind.skillUpdate:
        return 'تحديث مهارة';
    }
  }

  Color _kindColor(LearningEventKind kind) {
    switch (kind) {
      case LearningEventKind.newInfo:
        return Colors.blue;
      case LearningEventKind.correction:
        return Colors.orange;
      case LearningEventKind.experience:
        return Colors.green;
      case LearningEventKind.newSkill:
        return Colors.purple;
      case LearningEventKind.skillUpdate:
        return Colors.teal;
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = _kindColor(event.kind);

    return ListTile(
      leading: CircleAvatar(
        backgroundColor: color.withOpacity(0.15),
        child: Icon(Icons.lightbulb, color: color, size: 20),
      ),
      title: Text(
        event.title,
        style: const TextStyle(fontWeight: FontWeight.w500),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 2),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  _kindLabel(event.kind),
                  style: TextStyle(
                    color: color,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                event.sourceKey,
                style: TextStyle(
                  color: Colors.grey[600],
                  fontSize: 11,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (event.detail != null && event.detail!.isNotEmpty)
            Text(
              event.detail!,
              style: TextStyle(
                color: Colors.grey[700],
                fontSize: 12,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
      trailing: Text(
        '${event.at.day}/${event.at.month}/${event.at.year}',
        style: TextStyle(
          color: Colors.grey[500],
          fontSize: 11,
        ),
      ),
    );
  }
}
