import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'chat_api.dart';
import 'idrici_design.dart';

/// اختيار المستخدم المحفوظ على هذا الجهاز: لا يُرسل إلى الخادم ولا يتشاركه
/// مستخدم آخر. غيابه = الافتراضي (Groq) والسلوك السابق دون إرسال اختيار.
class ModelSelection {
  const ModelSelection(this.provider, this.model);

  final String provider;
  final String model;

  bool matches(ChatModelOption o) =>
      o.provider == provider && o.model == model;
}

/// يحفظ [ModelSelection] في ملف JSON صغير (نمط `SyncConsentStore`).
/// الملف المفقود أو التالف = لا اختيار سابق. لا يرمي أبداً.
class ModelSelectionStore {
  ModelSelectionStore({Future<File> Function()? file})
      : _fileProvider = file ?? _defaultFile;

  static const String fileName = 'idrici_model_selection.json';

  final Future<File> Function() _fileProvider;

  static Future<File> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  Future<ModelSelection?> read() async {
    try {
      final file = await _fileProvider();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      final provider = decoded['provider'];
      final model = decoded['model'];
      if (provider is! String || model is! String) return null;
      if (provider.isEmpty || model.isEmpty) return null;
      return ModelSelection(provider, model);
    } catch (_) {
      return null;
    }
  }

  /// true عند نجاح الحفظ.
  Future<bool> write(ModelSelection selection) async {
    try {
      final file = await _fileProvider();
      await file.writeAsString(
        jsonEncode({
          'provider': selection.provider,
          'model': selection.model,
        }),
        flush: true,
      );
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// القائمة المنسدلة للمزودين والنماذج، مثبّتة على زر [buttonContext]. كل نموذج
/// في سطر مستقل تحت اسم مزوده، وعلامة ✓ بجانب المختار حالياً [selected].
/// تعيد النموذج الذي اختاره المستخدم، أو null إن أُغلقت دون اختيار.
Future<ChatModelOption?> showModelMenu(
  BuildContext buttonContext, {
  required ChatModelCatalog catalog,
  required ChatModelOption? selected,
}) {
  final box = buttonContext.findRenderObject() as RenderBox;
  final overlay =
      Overlay.of(buttonContext).context.findRenderObject() as RenderBox;
  final rect = Rect.fromPoints(
    box.localToGlobal(Offset.zero, ancestor: overlay),
    box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
  );

  final items = <PopupMenuEntry<ChatModelOption>>[];
  String? lastGroup;

  for (final option in catalog.models) {
    final groupKey = '${option.provider}|${option.group}';
    if (groupKey != lastGroup) {
      lastGroup = groupKey;
      items.add(
        PopupMenuItem<ChatModelOption>(
          enabled: false,
          height: 30,
          child: Text(
            option.group,
            style: const TextStyle(
              color: IdriciColors.accentDeep,
              fontSize: IdriciType.label,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
    }

    final isSelected = selected != null &&
        selected.provider == option.provider &&
        selected.model == option.model;
    final subtitle = !option.available
        ? (option.reason == 'disabled' ? 'معطَّل في الخادم' : 'المفتاح غير مُعدّ')
        : (option.isDefault ? 'الافتراضي' : null);

    items.add(
      PopupMenuItem<ChatModelOption>(
        value: option,
        enabled: option.available,
        height: 44,
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    option.model,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: option.available
                          ? IdriciColors.text
                          : IdriciColors.textFaint,
                      fontSize: IdriciType.body,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: IdriciColors.textDim,
                        fontSize: IdriciType.micro,
                      ),
                    ),
                ],
              ),
            ),
            if (isSelected)
              const Padding(
                padding: EdgeInsetsDirectional.only(start: 8),
                child: Icon(
                  Icons.check_rounded,
                  size: 20,
                  color: IdriciColors.accent,
                ),
              ),
          ],
        ),
      ),
    );
  }

  // النموذج المحلي في نهاية القائمة دائماً، بعد جميع مزودي الخوادم.
  items.add(const PopupMenuItem<ChatModelOption>(
    enabled: false,
    height: 30,
    child: Text('التشغيل المحلي', style: TextStyle(
      color: IdriciColors.accentDeep,
      fontSize: IdriciType.label,
      fontWeight: FontWeight.w700,
    )),
  ));
  items.add(PopupMenuItem<ChatModelOption>(
    value: const ChatModelOption(
      provider: 'idrici_local', model: 'idrici-lm',
      group: 'Idrici LM (محلي)', available: true, reason: '', isDefault: false,
    ),
    height: 48,
    child: Row(children: [
      const Expanded(child: Text('Idrici LM', style: TextStyle(
        color: IdriciColors.text, fontSize: IdriciType.body,
      ))),
      if (selected?.provider == 'idrici_local')
        const Icon(Icons.check_rounded, color: IdriciColors.accent, size: 20),
    ]),
  ));

  return showMenu<ChatModelOption>(
    context: buttonContext,
    position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
    color: IdriciColors.raised,
    elevation: 6,
    constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(IdriciRadius.md),
      side: const BorderSide(color: IdriciColors.line),
    ),
    items: items,
  );
}
