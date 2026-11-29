import 'package:flutter/material.dart';

import 'idrici_design.dart' show IdriciColors;
import 'idrici_icons.dart';
import 'saf/saf_models.dart';
import 'saf/saf_service.dart';

/// Part 3B2 — minimal external-storage controls: choose a folder, show its
/// status, re-check access, release access. Uses only [SafService]; it never
/// touches the Brain database, which keeps working whatever happens here.
Future<void> showStorageSettingsSheet(
  BuildContext context, {
  SafService? service,
}) {
  final svc = service ?? SafService();
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: IdriciColors.surface,
    isScrollControlled: true,
    builder: (_) => StorageSettingsSheet(service: svc),
  );
}

/// Arabic label for a state (the app UI is Arabic).
String safStateLabel(SafStorageState state) {
  switch (state) {
    case SafStorageState.noFolderSelected:
      return 'لم يتم اختيار مجلد خارجي';
    case SafStorageState.selected:
      return 'تم اختيار المجلد — الوصول يعمل';
    case SafStorageState.cancelled:
      return 'أُلغي الاختيار';
    case SafStorageState.permissionDenied:
      return 'تم رفض الإذن';
    case SafStorageState.permissionRevoked:
      return 'تم سحب الإذن — اختر المجلد من جديد';
    case SafStorageState.folderInaccessible:
      return 'المجلد غير صالح أو لا يمكن الوصول إليه';
    case SafStorageState.storageUnavailable:
      return 'التخزين غير متاح (ربما أُزيلت بطاقة SD)';
    case SafStorageState.readWriteFailure:
      return 'المجلد للقراءة فقط — لا يمكن الكتابة';
    case SafStorageState.unsupportedPlatform:
      return 'غير مدعوم على هذا النظام';
    case SafStorageState.channelError:
      return 'خطأ في الاتصال بنظام أندرويد';
  }
}

class StorageSettingsSheet extends StatefulWidget {
  const StorageSettingsSheet({super.key, required this.service});
  final SafService service;

  @override
  State<StorageSettingsSheet> createState() => _StorageSettingsSheetState();
}

class _StorageSettingsSheetState extends State<StorageSettingsSheet> {
  SafStatusResult? _status;
  bool _busy = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    _run(() => widget.service.getStatus());
  }

  Future<void> _run(Future<SafStatusResult> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    SafStatusResult? result;
    try {
      result = await action();
    } catch (_) {
      result = null; // SafService never throws; defensive only
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (result != null) {
        // A cancelled pick keeps showing the previous status.
        if (result.state == SafStorageState.cancelled) {
          _note = safStateLabel(result.state);
        } else {
          _status = result;
          _note = result.warning;
        }
      }
    });
  }

  Future<void> _release() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: IdriciColors.surface,
        title: const Text('إلغاء الوصول'),
        content: const Text(
            'سيتم إلغاء إذن الوصول إلى المجلد فقط. لن يُحذف أي ملف من المجلد.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() => _busy = true);
    final released = await widget.service.releaseAccess();
    if (!mounted) return;
    final fresh = await widget.service.getStatus();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = fresh;
      _note = released.selectionCleared
          ? 'تم إلغاء الوصول'
          : safStateLabel(released.state);
    });
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final supported = widget.service.isSupported;
    final hasFolder = status != null &&
        status.state != SafStorageState.noFolderSelected &&
        status.state != SafStorageState.unsupportedPlatform;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'التخزين الخارجي',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text(
              'مجلد اختياري للنسخ الاحتياطي لاحقاً. قاعدة بيانات الوكيل تبقى في '
              'التخزين الداخلي وتعمل دائماً حتى لو كان هذا المجلد غير متاح.',
              style: TextStyle(color: IdriciColors.textDim, fontSize: 13),
            ),
            const SizedBox(height: 14),
            if (status == null)
              const Center(child: CircularProgressIndicator())
            else
              Text(safStateLabel(status.state)),
            if (_note != null && _note!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(_note!,
                  style: const TextStyle(color: IdriciColors.textDim, fontSize: 12)),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _busy || !supported
                      ? null
                      : () => _run(() => widget.service.selectFolder()),
                  icon: const IdriciIcon(IdriciIcons.folderOpen),
                  label: const Text('اختيار مجلد'),
                ),
                OutlinedButton.icon(
                  onPressed: _busy || !supported
                      ? null
                      : () => _run(() => widget.service.checkAccess()),
                  icon: const IdriciIcon(IdriciIcons.refresh),
                  label: const Text('فحص الوصول'),
                ),
                if (hasFolder)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _release,
                    icon: const IdriciIcon(IdriciIcons.linkOff),
                    label: const Text('إلغاء الوصول'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
