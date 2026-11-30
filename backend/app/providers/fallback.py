"""نتيجة اختيار المزود البديل بعد فشل المزود الأساسي (B109).

سؤال هذه الوحدة: بعد أن فشل طلب على مزود، **أي مزود آخر يصلح لاستلامه؟**
الجواب `FallbackSelection`: إما بديل مختار بسببه، وإما «لا بديل» بسببه.
المنطق نفسه في `ProviderRouter.fallback_for` (router.py)؛ هنا النتيجة
وأسبابها فقط، ليبقى المحرك صغيراً.

**قواعد الاختيار** (تنفَّذ فوق `evaluate_all` الذي بناه B107، لا بمنطق موازٍ):

1. **لا بديل لاختيار حدّده المستخدم.** المزود المحدَّد صراحةً أو بـ
   `IDRICI_PROVIDER` اختيار مقصود؛ إرسال بيانات المستخدم إلى مزود آخر دون
   موافقته تجاوز لإعداداته، فتكون النتيجة `pinned_by_user`. البديل لا يُبحث
   عنه إلا حين كان الاختيار الأصلي تلقائياً.
2. **المزودون المسجَّلون فقط، ديناميكياً.** يُقرأ السجل في لحظة الفشل: لا قائمة
   ثابتة، فأي نوع محوّل مسجَّل وأي صف إعدادات يدخل. المعطَّل (`enabled=false`)
   وناقص الإعداد (مفتاح أو عنوان) وغير المسجَّل نوعه لا يُختارون أبداً.
3. **القدرات المطلوبة للمهمة.** من تنقصه قدرة `required` (نص أو صور أو أدوات)
   يُستبعد. القدرة `preferred` لا تستبعد لكنها تُرتّب وتظهر تحذيراً (مثل
   «سيُتجاهل المرفق»).
4. **المزود الفاشل نفسه لا يكون بديلاً لنفسه.**
5. **«متاح الآن»:** فئة التوفر المسجَّلة في B106 هي `available` أو `unknown`.
   من حالته `limited` أو `unavailable` لا يُختار بديلاً (الطلب فشل أصلاً، فلا
   نُحوّله إلى مزود معروف بأنه لا يصلح).
6. **الترتيب بين الباقين** بمفتاح B107 نفسه: قدرات مفضَّلة ناقصة، ثم المزود
   الافتراضي المحفوظ (Groq في البداية) يسبق غيره، ثم `priority` في إعدادات
   المستخدم (الأصغر أولاً)، ثم الاسم.

**ليس هنا**: إعادة المحاولة (لا يُرسَل أي طلب)، ولا منع تكرار الاختيار على
المزود نفسه عبر طلبات متتالية (مرحلة لاحقة). النتيجة لا تحوي أي مفتاح ولا نص
خطأ مزود.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

# ---------------------------------------------------------------- رموز النتيجة
FB_SELECTED = "selected"               # وُجد بديل مناسب
FB_PINNED = "pinned_by_user"           # الاختيار الأصلي حدّده المستخدم
FB_NOT_A_FAILURE = "not_a_failure"     # الطلب نجح؛ لا حاجة لبديل
FB_NO_ALTERNATIVE = "no_alternative"   # لا مزود آخر يطابق الشروط

FALLBACK_MESSAGES = {
    FB_SELECTED: "اختير مزود بديل بعد فشل المزود الأساسي",
    FB_PINNED: ("المزود حدّده المستخدم صراحةً؛ لا يُحوَّل الطلب إلى مزود آخر "
                "دون موافقته"),
    FB_NOT_A_FAILURE: "الطلب لم يفشل؛ لا حاجة إلى بديل",
    FB_NO_ALTERNATIVE: "لا يوجد مزود آخر مسجَّل ومتاح ويدعم قدرات المهمة",
}


@dataclass
class FallbackSelection:
    """ما اختاره المحرك بعد فشل طلب: بديل أو لا بديل، مع السبب.

    `adapter` يُسلَّم للمحرك ليستعمله لاحقاً (إعادة المحاولة مرحلة لاحقة)؛
    ولا يدخل `to_dict`.
    """

    found: bool
    failed_provider: str
    failure_kind: str
    reason_code: str
    reason: str
    name: str = ""
    adapter: Any = field(default=None, repr=False)
    availability: str = "unknown"
    warnings: list[str] = field(default_factory=list)
    considered: list[Any] = field(default_factory=list)  # ProviderDecision
    requirements: Any = None                              # TaskRequirements

    def to_dict(self) -> dict[str, Any]:
        """وصف آمن للعرض والسجلات (بلا المحوّل ولا أي مفتاح)."""
        return {
            "found": self.found,
            "failed_provider": self.failed_provider,
            "failure_kind": self.failure_kind,
            "alternative": self.name or None,
            "reason_code": self.reason_code,
            "reason": self.reason,
            "availability": self.availability,
            "warnings": list(self.warnings),
            "requirements": (self.requirements.to_dict()
                             if self.requirements is not None else None),
            "considered": [d.to_dict() for d in self.considered],
        }
