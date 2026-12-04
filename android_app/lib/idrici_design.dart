import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'avatar_view.dart' show AgentState;
import 'chat_attachments.dart' show MessageImage;
import 'idrici_icons.dart';

/// نظام التصميم البصري لتطبيق Idrici — هوية «أبيض وبرتقالي».
///
/// الفكرة: صفحة بيضاء دافئة هادئة، وفي قلبها منصّة برتقالية فاتحة واحدة
/// يقف عليها الروبوت الأبيض. هذا هو الشيء الوحيد الجريء في الواجهة؛ كل ما
/// حوله ورقيّ وهادئ: أسطح بيضاء بحدود دقيقة، وبرتقالي أعمق قليلاً يُحجز
/// للفعل فقط (الميكروفون، الإرسال، الأزرار الأساسية، المفاتيح المفعّلة).
///
/// ألوان حالات الوكيل (الاستماع والتفكير والتحدث) تطابق في «الصبغة» لون
/// عيني الروبوت، لكنها أغمق قليلاً كي تُقرأ على الأسطح البيضاء.
abstract final class IdriciColors {
  // ---- الأسطح -------------------------------------------------------------

  /// خلفية الشاشة: أبيض دافئ.
  static const Color bg = Color(0xFFFBF8F3);

  /// منصّة الروبوت. تطابق لون حافة خلفية المجسم في avatar.html فلا يظهر حدّ.
  static const Color stage = Color(0xFFF79A55);

  /// الأشرطة والأدراج وأوراق القوائم.
  static const Color raised = Color(0xFFFFFFFF);

  /// البطاقات وردود الوكيل.
  static const Color surface = Color(0xFFFFFFFF);

  /// أسطح أخفض داخل البطاقات والقوائم.
  static const Color surfaceLow = Color(0xFFF6F1E9);

  /// حقول الإدخال.
  static const Color field = Color(0xFFF4EEE6);

  /// مناطق غائرة (صناديق الشيفرة والمخططات وما يشبهها).
  static const Color sunken = Color(0xFFF1EADF);

  /// الخطوط الفاصلة والحدود الدقيقة.
  static const Color line = Color(0xFFE8DFD3);

  /// حدود أوضح قليلاً (الأزرار المحدّدة، المفاتيح غير المفعّلة).
  static const Color lineStrong = Color(0xFFD3C8BA);

  // ---- لون الفعل: البرتقالي ----------------------------------------------

  /// الأزرار الأساسية والأيقونات التفاعلية. النص الأبيض عليه ≥ 3:1.
  static const Color accent = Color(0xFFE8590C);

  /// برتقالي أعمق للنص والروابط على الأسطح البيضاء (تباين ≥ 4.5:1).
  static const Color accentDeep = Color(0xFFBF4B08);

  /// خلفية فاتحة بصبغة برتقالية: رسالة المستخدم، مربعات الأيقونات، الحالة المفعّلة.
  static const Color accentSoft = Color(0xFFFFE9DA);

  /// حدّ العناصر ذات الخلفية [accentSoft].
  static const Color accentLine = Color(0xFFF6C6A3);

  /// لون النص والأيقونات فوق [accent].
  static const Color onAccent = Color(0xFFFFFFFF);

  // ---- النصوص --------------------------------------------------------------

  /// النص الأساسي: بنّي داكن دافئ (تباين 16:1 على الخلفية).
  static const Color text = Color(0xFF1E1A16);

  /// النص الثانوي (تباين ≥ 5.2:1 على كل أسطح التطبيق).
  static const Color textDim = Color(0xFF6B6157);

  /// المعطّل والتلميحات وما لا يلزم قراءته.
  static const Color textFaint = Color(0xFF8A7F74);

  // ---- الدلالات ------------------------------------------------------------

  /// خلفية رسالة الخطأ وحدودها.
  static const Color ember = Color(0xFFFDECE9);
  static const Color emberLine = Color(0xFFF1B9B1);

  /// خطأ / تحذير / نجاح / معلومة: مضبوطة للقراءة على الأبيض (≥ 4.8:1).
  static const Color danger = Color(0xFFC62828);
  static const Color warn = Color(0xFF9A5B00);
  static const Color ok = Color(0xFF1B7F4F);
  static const Color info = Color(0xFF0B7AA6);

  /// شريط الإشعارات المؤقت: سطح داكن دافئ بنص أبيض.
  static const Color inverse = Color(0xFF2B2520);
  static const Color onInverse = Color(0xFFFFFFFF);

  // ---- حالات الوكيل (الصبغة = صبغة عيني الروبوت) ---------------------------

  /// السكون: سماوي الروبوت.
  static const Color idle = Color(0xFF0AA0CC);
  static const Color listening = Color(0xFF14A36C);
  static const Color thinking = Color(0xFFD98600);
  static const Color speaking = Color(0xFF4C7DF0);
}

/// المسافات: سلّم واحد من مضاعفات 4.
abstract final class IdriciSpace {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
}

/// أنصاف الأقطار: أربع درجات فقط.
abstract final class IdriciRadius {
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 20;
  static const double xl = 28;
}

/// أحجام الخط. العربية لا تقبل تباعد الحروف، فالتمايز بالحجم والوزن وحدهما.
abstract final class IdriciType {
  static const double display = 24;
  static const double title = 18;
  static const double bodyLarge = 16;
  static const double body = 15.5;
  static const double label = 13;
  static const double micro = 12;
}

/// الظلال: دافئة بصبغة برتقالية خافتة بدل الرمادي المعتاد، وطبقتان فقط.
abstract final class IdriciShadow {
  /// حافة رفيعة تفصل السطح الأبيض عن الصفحة.
  static const List<BoxShadow> soft = [
    BoxShadow(color: Color(0x14804020), blurRadius: 10, offset: Offset(0, 2)),
  ];

  /// عنصر عائم: شريط الكتابة، أزرار المنصّة، الكبسولة الحالية.
  static const List<BoxShadow> lift = [
    BoxShadow(color: Color(0x1F804020), blurRadius: 22, offset: Offset(0, 8)),
    BoxShadow(color: Color(0x0F804020), blurRadius: 4, offset: Offset(0, 1)),
  ];
}

/// سمة التطبيق الفاتحة. تغيّر المظهر فقط ولا تمسّ السلوك.
ThemeData buildIdriciTheme() {
  final base = ThemeData(brightness: Brightness.light, useMaterial3: true);
  final scheme = ColorScheme.fromSeed(
    seedColor: IdriciColors.accent,
    brightness: Brightness.light,
  ).copyWith(
    primary: IdriciColors.accent,
    onPrimary: IdriciColors.onAccent,
    primaryContainer: IdriciColors.accentSoft,
    onPrimaryContainer: IdriciColors.accentDeep,
    secondary: IdriciColors.accentDeep,
    onSecondary: IdriciColors.onAccent,
    secondaryContainer: IdriciColors.accentSoft,
    onSecondaryContainer: IdriciColors.accentDeep,
    surface: IdriciColors.raised,
    onSurface: IdriciColors.text,
    onSurfaceVariant: IdriciColors.textDim,
    outline: IdriciColors.lineStrong,
    outlineVariant: IdriciColors.line,
    error: IdriciColors.danger,
  );

  final text = base.textTheme.apply(
    bodyColor: IdriciColors.text,
    displayColor: IdriciColors.text,
  );

  const cardRadius = BorderRadius.all(Radius.circular(IdriciRadius.lg));
  final buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(IdriciRadius.md + 2),
  );

  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: IdriciColors.bg,
    canvasColor: IdriciColors.raised,
    dividerColor: IdriciColors.line,
    iconTheme: const IconThemeData(color: IdriciColors.text),
    dividerTheme: const DividerThemeData(
      color: IdriciColors.line,
      space: 1,
      thickness: 1,
    ),
    // العربية لا تقبل تباعد الحروف؛ نكتفي بالحجم والوزن وارتفاع سطر مريح.
    textTheme: text.copyWith(
      titleLarge: text.titleLarge?.copyWith(
        fontSize: IdriciType.title + 2,
        fontWeight: FontWeight.w800,
        height: 1.35,
      ),
      titleMedium: text.titleMedium?.copyWith(
        fontSize: IdriciType.bodyLarge,
        fontWeight: FontWeight.w700,
        height: 1.4,
      ),
      bodyLarge: text.bodyLarge?.copyWith(
        fontSize: IdriciType.bodyLarge,
        height: 1.6,
      ),
      bodyMedium: text.bodyMedium?.copyWith(
        fontSize: IdriciType.body - 0.5,
        height: 1.6,
      ),
      bodySmall: text.bodySmall?.copyWith(
        fontSize: IdriciType.label,
        height: 1.5,
        color: IdriciColors.textDim,
      ),
      labelLarge: text.labelLarge?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: IdriciColors.bg,
      foregroundColor: IdriciColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
    ),
    drawerTheme: const DrawerThemeData(
      backgroundColor: IdriciColors.raised,
      surfaceTintColor: Colors.transparent,
      scrimColor: Color(0x802B2520),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: IdriciColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(IdriciRadius.xl),
        side: const BorderSide(color: IdriciColors.line),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: IdriciColors.raised,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(IdriciRadius.xl),
        ),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: IdriciColors.surface,
      surfaceTintColor: Colors.transparent,
      shadowColor: const Color(0x33804020),
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(IdriciRadius.md + 2),
        side: const BorderSide(color: IdriciColors.line),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: IdriciColors.inverse,
      contentTextStyle: const TextStyle(
        color: IdriciColors.onInverse,
        fontSize: 14,
        height: 1.5,
      ),
      actionTextColor: IdriciColors.accentLine,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(IdriciRadius.md + 2),
      ),
    ),
    cardTheme: const CardThemeData(
      color: IdriciColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: cardRadius,
        side: BorderSide(color: IdriciColors.line),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: IdriciColors.accent,
      textColor: IdriciColors.text,
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      iconColor: IdriciColors.accentDeep,
      collapsedIconColor: IdriciColors.textDim,
      textColor: IdriciColors.text,
      collapsedTextColor: IdriciColors.text,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? IdriciColors.onAccent
            : IdriciColors.textFaint,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? IdriciColors.accent
            : IdriciColors.sunken,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? IdriciColors.accent
            : IdriciColors.lineStrong,
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? IdriciColors.accent
            : Colors.transparent,
      ),
      checkColor: const WidgetStatePropertyAll(IdriciColors.onAccent),
      side: const BorderSide(color: IdriciColors.lineStrong, width: 1.5),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? IdriciColors.accent
            : IdriciColors.lineStrong,
      ),
    ),
    chipTheme: const ChipThemeData(
      backgroundColor: IdriciColors.surfaceLow,
      selectedColor: IdriciColors.accentSoft,
      disabledColor: IdriciColors.sunken,
      checkmarkColor: IdriciColors.accentDeep,
      side: BorderSide(color: IdriciColors.line),
      shape: StadiumBorder(),
      labelStyle: TextStyle(color: IdriciColors.text, fontSize: 13),
      secondaryLabelStyle:
          TextStyle(color: IdriciColors.accentDeep, fontSize: 13),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: IdriciColors.accent,
      foregroundColor: IdriciColors.onAccent,
      elevation: 3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(IdriciRadius.lg),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: IdriciColors.accent,
        foregroundColor: IdriciColors.onAccent,
        disabledBackgroundColor: IdriciColors.sunken,
        disabledForegroundColor: IdriciColors.textFaint,
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
        shape: buttonShape,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: IdriciColors.accentDeep,
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: IdriciColors.text,
        side: const BorderSide(color: IdriciColors.lineStrong),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
        shape: buttonShape,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: IdriciColors.field,
      hintStyle: const TextStyle(color: IdriciColors.textFaint),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(IdriciRadius.md + 2),
        borderSide: const BorderSide(color: IdriciColors.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(IdriciRadius.md + 2),
        borderSide: const BorderSide(color: IdriciColors.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(IdriciRadius.md + 2),
        borderSide: const BorderSide(color: IdriciColors.accent, width: 1.6),
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: IdriciColors.accent,
      linearTrackColor: IdriciColors.accentSoft,
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: IdriciColors.accent,
      selectionColor: Color(0x55E8590C),
      selectionHandleColor: IdriciColors.accent,
    ),
  );
}

/// اتجاه النص حسب أول حرف قوي فيه، فتُرتَّب الرسائل العربية والإنجليزية صحيحة.
TextDirection idriciTextDirection(String text) {
  for (final r in text.runes) {
    if ((r >= 0x0590 && r <= 0x08FF) || (r >= 0xFB1D && r <= 0xFEFC)) {
      return TextDirection.rtl;
    }
    if ((r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A)) {
      return TextDirection.ltr;
    }
  }
  return TextDirection.rtl;
}

// ---------------------------------------------------------------------------
// الشريط العلوي
// ---------------------------------------------------------------------------

/// هوية التطبيق: رمز وجه الروبوت (عينان وابتسامة على مربّع برتقالي) + الاسم.
class IdriciBrand extends StatelessWidget {
  const IdriciBrand({super.key});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: const [
        SizedBox(
          width: 32,
          height: 32,
          child: CustomPaint(painter: _MarkPainter()),
        ),
        SizedBox(width: 10),
        Flexible(
          child: Text(
            'Idrici',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 20,
              height: 1.1,
              color: IdriciColors.text,
            ),
          ),
        ),
      ],
    );
  }
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final body = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.width * 0.34),
    );
    canvas.drawRRect(body, Paint()..color = IdriciColors.accent);

    final eye = Paint()..color = IdriciColors.onAccent;
    final w = size.width, h = size.height;
    for (final s in [-1.0, 1.0]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(w / 2 + s * w * 0.18, h * 0.42),
            width: w * 0.14,
            height: h * 0.26,
          ),
          Radius.circular(w * 0.07),
        ),
        eye,
      );
    }
    final smile = Path()
      ..moveTo(w * 0.34, h * 0.70)
      ..quadraticBezierTo(w * 0.5, h * 0.82, w * 0.66, h * 0.70);
    canvas.drawPath(
      smile,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.8
        ..color = IdriciColors.onAccent,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// زر أداة في الشريط العلوي: مربّع أبيض بحدّ دقيق. الحالة المفعّلة تُرى
/// بالخلفية البرتقالية الفاتحة والأيقونة معًا، لا باللون وحده.
class IdriciToolButton extends StatelessWidget {
  const IdriciToolButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
    this.busy = false,
  });

  /// أحد مفاتيح [IdriciIcons].
  final String icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final color = active ? IdriciColors.accentDeep : IdriciColors.text;

    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        foregroundColor: color,
        backgroundColor:
            active ? IdriciColors.accentSoft : IdriciColors.surface,
        side: BorderSide(
          color: active ? IdriciColors.accentLine : IdriciColors.line,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(IdriciRadius.md),
        ),
        minimumSize: const Size(44, 44),
        fixedSize: const Size(44, 44),
      ),
      icon: busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: IdriciColors.accent,
              ),
            )
          : IdriciIcon(icon, size: 24, color: color),
    );
  }
}

/// زر اللغة: كبسولة بيضاء بحدّ دقيق تحمل أيقونة الترجمة.
class IdriciLanguageChip extends StatelessWidget {
  const IdriciLanguageChip({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: IdriciSpace.xs),
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: IdriciColors.text,
          backgroundColor: IdriciColors.surface,
          side: const BorderSide(color: IdriciColors.line),
          minimumSize: const Size(44, 40),
          padding: const EdgeInsets.symmetric(horizontal: IdriciSpace.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(IdriciRadius.lg),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const IdriciIcon(
              IdriciIcons.language,
              size: 16,
              color: IdriciColors.accentDeep,
            ),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// منصّة الروبوت
// ---------------------------------------------------------------------------

/// المنطقة المخصصة للروبوت: منصّة برتقالية فاتحة بزوايا كبيرة وظلّ دافئ.
///
/// الروبوت لا يُقصّ ولا يُغطّى: الأزرار ([dock]) في كبسولة واحدة على الحافة
/// اليمنى حيث لا يوجد مجسم، وسطر الحالة ([status]) كبسولة بيضاء تقف على
/// الحافة السفلية، والنص وصندوق الكتابة تحت المنصّة في العمود نفسه، فلا
/// يتقاطع شيء مع المجسم مهما تغيّر حجمه. الارتفاع الكلي = [height] + [chromeHeight].
class AvatarStage extends StatelessWidget {
  const AvatarStage({
    super.key,
    required this.height,
    required this.child,
    required this.status,
    this.dock,
  });

  /// ما تحجزه المنصّة فوق ارتفاعها: الهامش العلوي + نصف الكبسولة + الفاصل.
  static const double chromeHeight = 30;

  final double height;
  final Widget child;
  final Widget status;
  final Widget? dock;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, chromeHeight - 4),
      child: SizedBox(
        height: height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: IdriciColors.stage,
                  borderRadius: BorderRadius.circular(IdriciRadius.xl + 4),
                  boxShadow: IdriciShadow.lift,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(IdriciRadius.xl + 4),
                  child: child,
                ),
              ),
            ),
            if (dock != null) Positioned(top: 10, right: 10, child: dock!),
            Positioned(
              left: 0,
              right: 0,
              bottom: -16,
              child: Center(child: status),
            ),
          ],
        ),
      ),
    );
  }
}

/// أزرار التحكم الصغيرة على حافة المنصّة (الكاميرا، الرؤية، المحادثة الحرة)
/// مجمّعة في كبسولة بيضاء واحدة بدل دوائر منفصلة.
class IdriciDock extends StatelessWidget {
  const IdriciDock({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: IdriciColors.surface.withOpacity(0.94),
        borderRadius: BorderRadius.circular(IdriciRadius.xl),
        boxShadow: IdriciShadow.soft,
      ),
      child: Padding(
        padding: const EdgeInsets.all(IdriciSpace.xs),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: 2),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

class IdriciDockButton extends StatelessWidget {
  const IdriciDockButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
    this.busy = false,
  });

  final String icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final color = active ? IdriciColors.onAccent : IdriciColors.text;

    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: Material(
          color: active ? IdriciColors.accent : Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: IdriciColors.accent,
                        ),
                      )
                    : IdriciIcon(icon, size: 22, color: color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// سطر الحالة
// ---------------------------------------------------------------------------

/// كبسولة الحالة: أيقونة بلون الحالة (صبغته صبغة عيني الروبوت) ونص قصير.
class IdriciStatusLine extends StatelessWidget {
  const IdriciStatusLine({
    super.key,
    required this.state,
    required this.text,
  });

  final AgentState state;
  final String text;

  Color get _color {
    switch (state) {
      case AgentState.listening:
        return IdriciColors.listening;
      case AgentState.thinking:
        return IdriciColors.thinking;
      case AgentState.speaking:
        return IdriciColors.speaking;
      case AgentState.idle:
        return IdriciColors.idle;
    }
  }

  String get _icon {
    switch (state) {
      case AgentState.listening:
        return IdriciIcons.wave;
      case AgentState.thinking:
        return IdriciIcons.graph;
      case AgentState.speaking:
        return IdriciIcons.speaking;
      case AgentState.idle:
        return IdriciIcons.robot;
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = _color;
    final maxWidth = MediaQuery.sizeOf(context).width - 56;

    return Semantics(
      liveRegion: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        constraints: BoxConstraints(maxWidth: maxWidth, minHeight: 32),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: IdriciColors.surface,
          borderRadius: BorderRadius.circular(IdriciRadius.lg),
          border: Border.all(color: color.withOpacity(0.55)),
          boxShadow: IdriciShadow.lift,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IdriciIcon(_icon, size: 16, color: color),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: IdriciColors.text,
                  fontSize: IdriciType.label,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// الرسائل
// ---------------------------------------------------------------------------

/// رسالة واحدة في المحادثة.
///
/// ردّ الوكيل: سطح أبيض بحدّ رفيع وزاوية حادة نحو جهة الروبوت.
/// رسالة المستخدم: سطح برتقالي فاتح بنص داكن وزاوية حادة نحو جهة صاحبها.
class IdriciMessage extends StatelessWidget {
  const IdriciMessage({
    super.key,
    required this.text,
    required this.isUser,
    this.isError = false,
    this.withImage = false,
    this.isLocal = false,
    this.isPending = false,
    this.images = const <MessageImage>[],
  });

  final String text;
  final bool isUser;
  final bool isError;
  final bool withImage;
  final bool isLocal;
  final bool isPending;

  /// معاينات صور رفعها المستخدم؛ تظهر داخل الفقاعة فوق النص.
  final List<MessageImage> images;

  @override
  Widget build(BuildContext context) {
    final maxWidth = math.min(
      360.0,
      MediaQuery.sizeOf(context).width * 0.86,
    );

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (images.isNotEmpty) _MessageImages(images: images),
        if (withImage)
          const _MetaRow(icon: IdriciIcons.camera, label: null),
        Directionality(
          textDirection: idriciTextDirection(text),
          child: SelectableText(
            text,
            style: const TextStyle(
              fontSize: IdriciType.body,
              height: 1.6,
              color: IdriciColors.text,
            ),
          ),
        ),
        // ردّ ولّده نموذج إدريسي المحلي دون الخادم.
        if (isLocal)
          const _MetaRow(
            icon: IdriciIcons.phone,
            label: 'ردّ محلي من إدريسي (دون الخادم)',
          ),
        // رسالة محفوظة على الهاتف لم تصل الخادم بعد.
        if (isPending)
          const _MetaRow(
            icon: IdriciIcons.cloudOff,
            label: 'محفوظة على الهاتف',
          ),
      ],
    );

    final BoxDecoration decoration;

    if (isError) {
      decoration = BoxDecoration(
        color: IdriciColors.ember,
        borderRadius: BorderRadius.circular(IdriciRadius.lg),
        border: Border.all(color: IdriciColors.emberLine),
      );
    } else if (isUser) {
      decoration = BoxDecoration(
        color: IdriciColors.accentSoft,
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(IdriciRadius.lg),
          topRight: Radius.circular(IdriciRadius.lg),
          bottomLeft: Radius.circular(IdriciRadius.lg),
          bottomRight: Radius.circular(4),
        ),
        border: Border.all(color: IdriciColors.accentLine),
      );
    } else {
      decoration = BoxDecoration(
        color: IdriciColors.surface,
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(IdriciRadius.lg),
          topRight: Radius.circular(IdriciRadius.lg),
          bottomLeft: Radius.circular(4),
          bottomRight: Radius.circular(IdriciRadius.lg),
        ),
        border: Border.all(color: IdriciColors.line),
      );
    }

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: maxWidth),
        margin: const EdgeInsets.only(bottom: IdriciSpace.md),
        padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
        decoration: decoration,
        child: body,
      ),
    );
  }
}

/// صور المستخدم المرفقة داخل فقاعته: صورة واحدة بحجم أكبر، وعدّة صور شبكة.
/// الضغط على أي صورة يفتحها كبيرة. فشل فكّ الصورة يُظهر بديلاً صريحاً لا
/// صورة وهمية.
class _MessageImages extends StatelessWidget {
  const _MessageImages({required this.images});

  final List<MessageImage> images;

  @override
  Widget build(BuildContext context) {
    final single = images.length == 1;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final image in images)
            GestureDetector(
              onTap: () => _showFullImage(context, image),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(IdriciRadius.md),
                child: single
                    ? ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: 240,
                          maxHeight: 300,
                          minWidth: 96,
                          minHeight: 96,
                        ),
                        child: Image.memory(
                          image.bytes,
                          fit: BoxFit.contain,
                          cacheWidth: 600,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) =>
                              _BrokenImage(name: image.name),
                        ),
                      )
                    : SizedBox(
                        width: 104,
                        height: 104,
                        child: Image.memory(
                          image.bytes,
                          fit: BoxFit.cover,
                          cacheWidth: 300,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) =>
                              _BrokenImage(name: image.name),
                        ),
                      ),
              ),
            ),
        ],
      ),
    );
  }

  static void _showFullImage(BuildContext context, MessageImage image) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(8),
        child: GestureDetector(
          onTap: () => Navigator.of(dialogContext).pop(),
          child: InteractiveViewer(
            minScale: 0.8,
            maxScale: 5,
            child: Image.memory(
              image.bytes,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => _BrokenImage(name: image.name),
            ),
          ),
        ),
      ),
    );
  }
}

class _BrokenImage extends StatelessWidget {
  const _BrokenImage({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 104,
      height: 104,
      color: IdriciColors.sunken,
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.broken_image_outlined,
              size: 24, color: IdriciColors.textDim),
          const SizedBox(height: 4),
          Text(
            'تعذّر عرض الصورة',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: IdriciType.micro,
              color: IdriciColors.textDim,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.icon, required this.label});

  final String icon;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IdriciIcon(icon, size: 14, color: IdriciColors.textDim),
          if (label != null) ...[
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label!,
                style: const TextStyle(
                  fontSize: IdriciType.micro,
                  color: IdriciColors.textDim,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// الحالة الفارغة: دعوة قصيرة للبدء، بأيقونة الميكروفون نفسها التي ستضغطها.
class IdriciEmptyHint extends StatelessWidget {
  const IdriciEmptyHint({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(28, 12, 28, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: const [
            DecoratedBox(
              decoration: BoxDecoration(
                color: IdriciColors.accentSoft,
                shape: BoxShape.circle,
              ),
              child: SizedBox(
                width: 52,
                height: 52,
                child: Center(
                  child: IdriciIcon(
                    IdriciIcons.mic,
                    size: 24,
                    color: IdriciColors.accentDeep,
                  ),
                ),
              ),
            ),
            SizedBox(height: IdriciSpace.md),
            Text(
              'ابدأ بالحديث أو الكتابة',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: IdriciColors.text,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            SizedBox(height: 6),
            Text(
              'اضغط الميكروفون وتحدث، أو اكتب رسالتك. سأردّ عليك بصوتي.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: IdriciColors.textDim,
                fontSize: 14,
                height: 1.7,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// القوائم (لوحة مخ الوكيل)
// ---------------------------------------------------------------------------

/// صف قائمة مسطّح: مربّع أيقونة برتقالي فاتح، عنوان، وسهم. بلا بطاقة حول
/// كل صف؛ الفصل بالمسافة وحدها.
class IdriciMenuTile extends StatelessWidget {
  const IdriciMenuTile({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
  });

  final String icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: IdriciSpace.xs),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(IdriciRadius.lg),
        child: InkWell(
          borderRadius: BorderRadius.circular(IdriciRadius.lg),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 60),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: IdriciSpace.sm,
                vertical: IdriciSpace.sm,
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: IdriciColors.accentSoft,
                      borderRadius: BorderRadius.circular(IdriciRadius.md),
                    ),
                    alignment: Alignment.center,
                    child: IdriciIcon(
                      icon,
                      size: 22,
                      color: IdriciColors.accentDeep,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: IdriciType.bodyLarge,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const IdriciIcon(
                    IdriciIcons.back,
                    size: 22,
                    color: IdriciColors.textFaint,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// شريط الكتابة
// ---------------------------------------------------------------------------

/// شريط الكتابة: كبسولة بيضاء عائمة فيها الحقل وزر الإرسال، وبجانبها
/// الميكروفون البرتقالي — هو الفعل الأول في تطبيق صوتي، فهو الأكبر والأقوى.
class IdriciComposer extends StatelessWidget {
  const IdriciComposer({
    super.key,
    required this.controller,
    required this.hint,
    required this.busy,
    required this.listening,
    required this.micIcon,
    required this.onSend,
    required this.onMic,
    this.onModelMenu,
    this.onAttach,
    this.hasAttachments = false,
    this.attachmentStrip,
  });

  final TextEditingController controller;
  final String hint;

  /// الوكيل يفكر الآن: يُعطَّل الإرسال والميكروفون.
  final bool busy;

  /// الميكروفون مفتوح: تظهر حلقة نبض حوله.
  final bool listening;

  /// أحد مفاتيح [IdriciIcons].
  final String micIcon;
  final VoidCallback onSend;
  final VoidCallback onMic;

  /// زر اختيار المزود/النموذج (يسار الحقل، العلوي). يستلم سياق الزر ليُثبَّت
  /// عليه القائمة المنسدلة. null مع [onAttach] null = لا يظهر الزوج أصلاً.
  final void Function(BuildContext buttonContext)? onModelMenu;

  /// زر «+» لإرفاق الملفات (يسار الحقل، السفلي).
  final VoidCallback? onAttach;

  /// توجد مرفقات مختارة: يصحّ الإرسال ولو كان النص فارغاً.
  final bool hasAttachments;

  /// شريط المرفقات المختارة فوق الحقل (اختياري).
  final Widget? attachmentStrip;

  @override
  Widget build(BuildContext context) {
    final showSideButtons = onModelMenu != null || onAttach != null;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      color: IdriciColors.bg,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (attachmentStrip != null) attachmentStrip!,
          Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (showSideButtons) ...[
            _ComposerSideButtons(
              busy: busy,
              onModelMenu: onModelMenu,
              onAttach: onAttach,
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: IdriciColors.surface,
                borderRadius: BorderRadius.circular(IdriciRadius.xl + 2),
                border: Border.all(color: IdriciColors.line),
                boxShadow: IdriciShadow.soft,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: controller,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => onSend(),
                      style: const TextStyle(
                        color: IdriciColors.text,
                        fontSize: IdriciType.body,
                        height: 1.5,
                      ),
                      decoration: InputDecoration(
                        hintText: hint,
                        hintStyle: const TextStyle(
                          color: IdriciColors.textFaint,
                        ),
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.fromLTRB(
                          20,
                          14,
                          8,
                          14,
                        ),
                      ),
                    ),
                  ),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: controller,
                    builder: (context, value, _) {
                      final ready = (value.text.trim().isNotEmpty ||
                              hasAttachments) &&
                          !busy;

                      return Padding(
                        padding: const EdgeInsets.all(5),
                        child: IconButton(
                          tooltip: 'إرسال',
                          onPressed: busy ? null : onSend,
                          style: IconButton.styleFrom(
                            foregroundColor: ready
                                ? IdriciColors.onAccent
                                : IdriciColors.textFaint,
                            backgroundColor: ready
                                ? IdriciColors.accent
                                : IdriciColors.sunken,
                            disabledBackgroundColor: IdriciColors.sunken,
                            minimumSize: const Size(44, 44),
                          ),
                          icon: IdriciIcon(
                            IdriciIcons.send,
                            size: 22,
                            color: ready
                                ? IdriciColors.onAccent
                                : IdriciColors.textFaint,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          IdriciMicButton(
            icon: micIcon,
            listening: listening,
            onPressed: busy ? null : onMic,
          ),
        ],
      ),
        ],
      ),
    );
  }
}

/// زرّان صغيران فوق بعضهما يسار الحقل: اختيار النموذج (خط أفقي قصير ورأس سهم
/// للأسفل) ثم «+» للمرفقات. لا يحملان نصاً ولا اسم المزود المختار.
class _ComposerSideButtons extends StatelessWidget {
  const _ComposerSideButtons({
    required this.busy,
    required this.onModelMenu,
    required this.onAttach,
  });

  final bool busy;
  final void Function(BuildContext buttonContext)? onModelMenu;
  final VoidCallback? onAttach;

  @override
  Widget build(BuildContext context) {
    final modelEnabled = !busy && onModelMenu != null;
    final attachEnabled = !busy && onAttach != null;
    final modelColor =
        modelEnabled ? IdriciColors.accentDeep : IdriciColors.textFaint;
    final attachColor =
        attachEnabled ? IdriciColors.accentDeep : IdriciColors.textFaint;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Builder(
          builder: (buttonContext) => _MiniRoundButton(
            tooltip: 'اختيار النموذج',
            onTap: modelEnabled ? () => onModelMenu!(buttonContext) : null,
            child: CustomPaint(
              size: const Size(18, 18),
              painter: _ModelGlyphPainter(modelColor),
            ),
          ),
        ),
        const SizedBox(height: 4),
        _MiniRoundButton(
          tooltip: 'إضافة ملفات',
          onTap: attachEnabled ? onAttach : null,
          child: IdriciIcon(IdriciIcons.plus, size: 18, color: attachColor),
        ),
      ],
    );
  }
}

class _MiniRoundButton extends StatelessWidget {
  const _MiniRoundButton({
    required this.tooltip,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: IdriciShadow.soft,
        ),
        child: Material(
          color: IdriciColors.surface,
          shape: const CircleBorder(
            side: BorderSide(color: IdriciColors.line),
          ),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 30,
              height: 30,
              child: Center(child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// خط أفقي قصير في الوسط ورأس سهم متجه للأسفل (وليس سهماً كاملاً).
class _ModelGlyphPainter extends CustomPainter {
  const _ModelGlyphPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final w = size.width;
    final h = size.height;

    canvas.drawLine(
      Offset(w * 0.28, h * 0.26),
      Offset(w * 0.72, h * 0.26),
      paint,
    );

    final head = Path()
      ..moveTo(w * 0.24, h * 0.52)
      ..lineTo(w * 0.5, h * 0.78)
      ..lineTo(w * 0.76, h * 0.52);
    canvas.drawPath(head, paint);
  }

  @override
  bool shouldRepaint(covariant _ModelGlyphPainter old) => old.color != color;
}

/// معلومات مرفق واحد لعرضه قبل الإرسال.
class IdriciAttachmentChipData {
  const IdriciAttachmentChipData({
    required this.name,
    required this.detail,
    required this.icon,
    required this.onRemove,
    this.uploadProgress,
    this.uploadComplete = false,
    this.thumbnail,
  });

  /// معاينة مصغّرة حقيقية للصورة المختارة (بدل الأيقونة)، أو null لغير الصور.
  final Uint8List? thumbnail;

  final String name;

  /// النوع والحجم، مثل «PDF · 1.2MB».
  final String detail;
  final IconData icon;

  /// null أثناء الرفع (لا إزالة أثناء الإرسال).
  final VoidCallback? onRemove;
  final double? uploadProgress;
  final bool uploadComplete;
}

/// شريط المرفقات المختارة فوق شريط الكتابة: اسم ونوع وحجم وزر إزالة، مع حالة
/// الرفع [uploadLabel] حين يكون الإرسال جارياً.
class IdriciAttachmentStrip extends StatelessWidget {
  const IdriciAttachmentStrip({
    super.key,
    required this.items,
    this.uploadLabel,
  });

  final List<IdriciAttachmentChipData> items;

  /// نص حالة الرفع؛ يظهر معه مؤشر تقدّم غير محدد.
  final String? uploadLabel;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 52,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                final item = items[i];

                return Container(
                  constraints: const BoxConstraints(maxWidth: 220),
                  padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 4, 6),
                  decoration: BoxDecoration(
                    color: IdriciColors.accentSoft,
                    borderRadius: BorderRadius.circular(IdriciRadius.md),
                    border: Border.all(color: IdriciColors.accentLine),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (item.uploadProgress != null)
                        SizedBox(width: 28, height: 28, child: Stack(
                          alignment: Alignment.center,
                          children: [
                            CircularProgressIndicator(value: item.uploadProgress,
                              strokeWidth: 2.5, color: IdriciColors.accent),
                            Text('${(item.uploadProgress! * 100).round()}%',
                              style: const TextStyle(fontSize: 7,
                                color: IdriciColors.text, fontWeight: FontWeight.w700)),
                          ],
                        ))
                      else if (item.uploadComplete)
                        const Icon(Icons.check_circle, size: 22, color: Colors.green)
                      else if (item.thumbnail != null)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: SizedBox(
                            width: 36,
                            height: 36,
                            child: Image.memory(
                              item.thumbnail!,
                              fit: BoxFit.cover,
                              cacheWidth: 120,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) => Icon(item.icon,
                                  size: 20, color: IdriciColors.accentDeep),
                            ),
                          ),
                        )
                      else
                        Icon(item.icon, size: 20, color: IdriciColors.accentDeep),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: IdriciColors.text,
                                fontSize: IdriciType.label,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              item.detail,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: IdriciColors.textDim,
                                fontSize: IdriciType.micro,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'إزالة المرفق',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: item.onRemove,
                        icon: IdriciIcon(
                          IdriciIcons.close,
                          size: 16,
                          color: item.onRemove == null
                              ? IdriciColors.textFaint
                              : IdriciColors.textDim,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          if (uploadLabel != null) ...[
            const SizedBox(height: 6),
            const ClipRRect(
              borderRadius: BorderRadius.all(Radius.circular(4)),
              child: LinearProgressIndicator(
                minHeight: 3,
                color: IdriciColors.accent,
                backgroundColor: IdriciColors.sunken,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              uploadLabel!,
              style: const TextStyle(
                color: IdriciColors.textDim,
                fontSize: IdriciType.micro,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// زر الميكروفون: دائرة برتقالية مليئة وحلقة نبض أثناء الاستماع (تتوقف عند
/// تفعيل «تقليل الحركة» في الجهاز وتبقى حلقة ثابتة). أثناء الاستماع يتحول
/// إلى لون حالة الاستماع نفسه الذي تراه في عيني الروبوت وسطر الحالة.
class IdriciMicButton extends StatefulWidget {
  const IdriciMicButton({
    super.key,
    required this.icon,
    required this.listening,
    required this.onPressed,
  });

  /// أحد مفاتيح [IdriciIcons].
  final String icon;
  final bool listening;
  final VoidCallback? onPressed;

  @override
  State<IdriciMicButton> createState() => _IdriciMicButtonState();
}

class _IdriciMicButtonState extends State<IdriciMicButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  void _sync() {
    final reduce = MediaQuery.disableAnimationsOf(context);

    if (widget.listening && !reduce) {
      if (!_pulse.isAnimating) _pulse.repeat();
    } else {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant IdriciMicButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final on = widget.listening;
    final fill = on
        ? IdriciColors.listening
        : (enabled ? IdriciColors.accent : IdriciColors.sunken);
    final fg = (on || enabled) ? IdriciColors.onAccent : IdriciColors.textFaint;

    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        IgnorePointer(
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (context, _) {
              final t = _pulse.value;

              return Transform.scale(
                scale: 1 + 0.45 * t,
                child: Opacity(
                  opacity: on ? (1 - t) * 0.55 : 0,
                  child: Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: IdriciColors.listening,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: enabled
                ? [
                    BoxShadow(
                      color: fill.withOpacity(0.32),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ]
                : null,
          ),
          child: IconButton(
            tooltip: 'تحدث',
            onPressed: widget.onPressed,
            style: IconButton.styleFrom(
              backgroundColor: fill,
              disabledBackgroundColor: IdriciColors.sunken,
              minimumSize: const Size(56, 56),
              fixedSize: const Size(56, 56),
            ),
            icon: IdriciIcon(widget.icon, size: 26, color: fg),
          ),
        ),
      ],
    );
  }
}
