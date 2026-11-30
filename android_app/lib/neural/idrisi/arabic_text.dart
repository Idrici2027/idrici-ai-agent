/// أدوات مطابقة عربية خفيفة للبحث والربط (لا علاقة لها بترميز النموذج).
class ArabicText {
  const ArabicText._();

  static final RegExp _diacritics = RegExp('[ـً-ْٰ]');
  static final RegExp _words = RegExp(r'[\p{L}\p{N}_]+', unicode: true);

  static const Set<String> stopWords = {
    'ما', 'ماذا', 'من', 'هل', 'في', 'على', 'عن', 'الى', 'الي', 'هو', 'هي', 'هذا', 'هذه',
    'ذلك', 'تلك', 'كيف', 'متي', 'اين', 'لماذا', 'كم', 'لا', 'نعم', 'ان', 'انا', 'انت',
    'مع', 'او', 'ثم', 'قد', 'كان', 'يكون', 'لي', 'لك', 'له', 'بعد', 'قبل', 'التي', 'الذي',
    'اي', 'كل', 'بين', 'حتي', 'ايضا', 'لم', 'لن', 'يا', 'اذا', 'عند', 'وما',
    'اولا', 'وكيف', 'اريد', 'اعرف', 'تذكر', 'تعرف', 'اخبرني', 'قل', 'قلت', 'لنا',
    'نحن', 'مني', 'منك', 'بها', 'به', 'فيه', 'فيها', 'عليه', 'عليها', 'المستخدم', 'يوم',
    'الساعه', 'اشرح', 'عرف', 'خطوات', 'طريقه', 'الحل', 'فشل', 'نجح', 'بسبب',
  };

  /// تطبيع بحثي: توحيد الهمزات والياء/الألف المقصورة وحذف التشكيل وتصغير اللاتينية.
  static String key(String text) {
    var t = text.toLowerCase().replaceAll(_diacritics, '');
    t = t
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ٱ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه');
    return t;
  }

  static String _stem(String w) {
    var s = w;
    for (final p in const ['وال', 'بال', 'كال', 'لل', 'فال', 'ال']) {
      if (s.startsWith(p) && s.length - p.length >= 3) {
        s = s.substring(p.length);
        break;
      }
    }
    if (s.length > 3 && s.endsWith('ي')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.length > 4 &&
        (s.endsWith('ها') ||
            s.endsWith('هم') ||
            s.endsWith('ات') ||
            s.endsWith('ون') ||
            s.endsWith('ين'))) {
      s = s.substring(0, s.length - 2);
    }
    if (s.length > 3 && s.endsWith('ه')) {
      s = s.substring(0, s.length - 1);
    }
    // بادئة الفعل المضارع (ي/ت/ن/ا) تُحذف ليتطابق «يسكن» و«أسكن» و«تسكن».
    if (s.length >= 3 && 'يتنا'.contains(s[0])) {
      s = s.substring(1);
    }
    return s;
  }

  /// مفاهيم الملف الشخصي: كلمات متقاربة المعنى تُضاف لها علامة مفهوم مشتركة كي
  /// يطابق «ما مشروبي المفضل» الذكرى «يفضل المستخدم القهوة». مطابقة معجمية فقط،
  /// وليست فهماً دلالياً.
  static const Map<String, Set<String>> concepts = {
    '#اسم': {'اسم', 'لقب'},
    '#سكن': {
      'سكن', 'منزل', 'بيت', 'مدينه', 'عنوان', 'عيش',
      'قيم', 'اقامه', 'بلده', 'بلد', 'مدينت'
    },
    '#شراب': {'مشروب', 'شرب', 'قهوه', 'شاي', 'عصير', 'حليب', 'ماء'},
    '#هوايه': {'هوايه', 'حب', 'هوي', 'استمتع', 'هوايت'},
    '#عمل': {
      'عمل', 'مهنه', 'وظيفه', 'شغل', 'اشتغل', 'مهن',
      'مهنت', 'وظيفت'
    },
  };

  /// كلمات مفتاحية مجذَّرة بخفة بلا كلمات الوقف، مع علامات المفاهيم.
  static Set<String> terms(String text) {
    final out = <String>{};
    for (final m in _words.allMatches(key(text))) {
      final w = m.group(0)!;
      if (w.length < 2 || stopWords.contains(w)) continue;
      final s = _stem(w);
      if (s.length >= 2 && !stopWords.contains(s)) out.add(s);
    }
    for (final e in concepts.entries) {
      if (out.any(e.value.contains)) out.add(e.key);
    }
    return out;
  }
}
