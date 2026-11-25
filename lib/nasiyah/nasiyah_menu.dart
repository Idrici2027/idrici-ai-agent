import 'package:flutter/material.dart';

import 'code_release_downloader.dart';

/// واجهة «الناصية»: أيقونة شمس وقائمة بزرين.
/// C8: «حمّل كودي السابق» يحمّل ZIP آخر إصدار GitHub مستقر ويحفظه عبر SAF.
/// «حدّثني لهذا الكود» ما زال بلا وظيفة (مرحلة لاحقة).

const String nasiyahLoadPreviousLabel = 'حمّل كودي السابق';
const String nasiyahUpdateLabel = 'حدّثني لهذا الكود';
const String nasiyahLaterNotice = 'ستُفعَّل هذه الوظيفة في مرحلة لاحقة.';

enum NasiyahAction { loadPrevious, update }

typedef NasiyahLoadRunner = Future<NasiyahLoadOutcome> Function(
    void Function(NasiyahProgress) onProgress);

class NasiyahSunButton extends StatefulWidget {
  const NasiyahSunButton({super.key, this.loadRunner});

  /// للاختبار؛ الافتراضي [NasiyahCodeLoader.loadPreviousCode].
  final NasiyahLoadRunner? loadRunner;

  static const Key buttonKey = Key('nasiyah_sun_button');
  static const Key progressKey = Key('nasiyah_progress');
  static const Key resultKey = Key('nasiyah_result');

  @override
  State<NasiyahSunButton> createState() => _NasiyahSunButtonState();
}

class _NasiyahSunButtonState extends State<NasiyahSunButton> {
  bool _busy = false;

  void _notifyLater(String label) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(
      content: Directionality(
        textDirection: TextDirection.rtl,
        child: Text('$label: $nasiyahLaterNotice'),
      ),
    ));
  }

  Future<void> _loadPrevious() async {
    if (_busy) return;
    _busy = true;
    final progress = ValueNotifier<NasiyahProgress>(
        const NasiyahProgress('جارٍ البدء…'));
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            key: NasiyahSunButton.progressKey,
            title: const Text(nasiyahLoadPreviousLabel),
            content: ValueListenableBuilder<NasiyahProgress>(
              valueListenable: progress,
              builder: (_, p, __) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.label),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: p.fraction),
                  if (p.fraction != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('${(p.fraction! * 100).round()}%'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    NasiyahLoadOutcome outcome;
    try {
      final runner =
          widget.loadRunner ?? NasiyahCodeLoader().loadPreviousCode;
      outcome = await runner((p) => progress.value = p);
    } catch (e) {
      outcome = NasiyahLoadOutcome(
          NasiyahLoadStatus.failed, 'خطأ غير متوقع: $e');
    }
    progress.dispose();
    _busy = false;
    if (!mounted) return;
    navigator.pop(); // إغلاق نافذة التقدم
    await showDialog<void>(
      context: context,
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: NasiyahSunButton.resultKey,
          title: Text(outcome.isSuccess ? 'تم بنجاح' : 'لم يكتمل'),
          content: Text(outcome.message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
              child: const Text('حسناً'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<NasiyahAction>(
      key: NasiyahSunButton.buttonKey,
      tooltip: 'الناصية',
      padding: EdgeInsets.zero,
      icon: const Text('☀️', style: TextStyle(fontSize: 22)),
      onSelected: (action) {
        switch (action) {
          case NasiyahAction.loadPrevious:
            _loadPrevious();
          case NasiyahAction.update:
            _notifyLater(nasiyahUpdateLabel);
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(
          value: NasiyahAction.loadPrevious,
          child: Text(nasiyahLoadPreviousLabel),
        ),
        PopupMenuItem(
          value: NasiyahAction.update,
          child: Text(nasiyahUpdateLabel),
        ),
      ],
    );
  }
}
