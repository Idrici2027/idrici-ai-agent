"""التعلّم من إخفاقات التنفيذ (B87) مع حماية الأسرار (B88) وإدارة الاحتفاظ (B89)
وتحليل الأنماط (B90)
والتوصيات (B91) وحلقة التعلّم من نتائج التنفيذ (B92).

جدول إضافي فقط (CREATE TABLE IF NOT EXISTS). التجارب والمهارات وإصدارات
المهارات وسجل التشغيل الأصلية تحتفظ بمعناها ولا يلمسها هذا الكود أبداً:
صف الإخفاق يشير إليها فقط (`experience_id` و`source`/`source_id`).

* `record`  - صف واحد لكل خطوة أداة فاشلة: المهمة والمهارة (المعرّف والإصدار
              والاسم) والخطوة والأداة ونوع الإخفاق وسبب الإخفاق (بعد تنقيته
              من الأسرار)، مع السبب المحتمل، ومع درس قابل لإعادة الاستخدام
              عندما يكون السبب معروفاً.
* `similar` - إخفاقات سابقة تشبه مهمة جديدة أو خطة مهارة جديدة، مجمّعة،
              الأحدث والأكثر تشابهاً أولاً.
* `recent`  - أحدث الإخفاقات للمالك (تُعرض عبر المسار `/failures`).

الحماية من الأسرار (B88): كل نص قبل أن يُخزَّن في `record` يمرّ عبر
`sanitize_secrets` (تنقية مركزية واحدة)، وكل نص يُعاد من `recent` و`similar`
يمرّ عبرها أيضاً، حتى لو كان الصف قديماً ومخزَّناً قبل هذه الحماية. فلا تُخزَّن
كلمات المرور ولا مفاتيح API ولا الرموز السرية، ولا تُعاد إلى المستدعي أو إلى
النموذج.

السبب والدرس يأتيان من قواعد ثابتة تُطبَّق على نص الخطأ واسم الأداة: لا يُستدعى
أي نموذج، ولا يُنفَّذ أي شيء، ولا يُخترع أي شيء. إن لم يحدّد النص السبب فيكون
السبب "unknown" ولا يوجد درس. الدروس تحذّر فقط: لا شيء هنا يمنع مهمة أو
تشغيلاً أو إعادة محاولة، ولا تُعدَّل أي مهارة.

إدارة الاحتفاظ والتنظيف (B89): لا جدول جديد ولا نظام موازٍ؛ كل شيء على الجدول
`execution_failures` نفسه.

* مدة الاحتفاظ قابلة للضبط (`FailureLimits.retention_days`، المتغير
  `IDRICI_FAILURE_RETENTION_DAYS`، الافتراضي 90 يوماً، الحد الأدنى 7 أيام فلا
  يمكن ضبطها بحيث تُحذف سجلات حديثة). الإخفاقات الأقدم منها لا تُسترجع.
* `purge_old` يحذف السجلات الأقدم من مدة الاحتفاظ فقط، لمالك واحد، على
  دفعات محدودة، وفي معاملة واحدة، ولا يحذف إلا من `execution_failures`:
  التجارب والمهارات وإصداراتها وسجل التشغيل لا تُمسّ أبداً. السجلات المحمية
  لا تُحذف مهما كان عمرها: كل سجل يشير إلى تجربة قيد المراجعة (فئتها
  `proposed`: مقترحة وغير مؤكَّدة بعد)، أو إلى تجربة قيد الاسترجاع (استُرجعت
  في المدة نفسها، أي ما زالت مستخدَمة). يوجد وضع `dry_run` للمعاينة دون حذف.
* حدود الاسترجاع قابلة للضبط وبسقوف صلبة: `recent` و`similar` لا يحمّلان
  أكثر من العدد المسموح مهما طُلب (`IDRICI_FAILURE_RECENT_MAX` و
  `IDRICI_FAILURE_SIMILAR_MAX` و`IDRICI_FAILURE_SCAN_ROWS`).
  القيم غير الصالحة أو خارج المدى تُتجاهل وتبقى الافتراضية.

تحليل الأنماط المتكررة (B90): قراءة فقط من الجدول نفسه، دون جدول أو نظام موازٍ.

* `patterns` يجمّع الإخفاقات حسب (المهارة، الأداة، السبب)، ويعتبر المجموعة
  متكررة إن ظهرت `min_count` مرة فأكثر (افتراضياً مرتان)، ويحسب لكل مجموعة:
  عدد المرات، وعدد المهام/التشغيلات المتأثرة (التأثير)، وأول ظهور وآخر ظهور،
  ومعدل التكرار في الأسبوع (`per_week`) ونسبتها من كل الإخفاقات الممسوحة،
  وإن كانت ظهرت خلال آخر 7 أيام. الترتيب: الأكثر تأثيراً ثم الأكثر تكراراً
  ثم الأحدث. لكل مجموعة مراجع إلى السجلات الأصلية (`failure_ids` و`sources`).
* `briefing` يحوّل ذلك إلى ملخص نصي قصير يسترجعه الوكيل قبل تخطيط مهمة
  مشابهة (يقرؤه `AgentExecutor.start`، وتعرضه الواجهة `GET /failures/patterns`).
* كله تحذير وإعلام فقط: لا يغيّر مهارة ولا يمنع مهمة أو تشغيلاً أو إعادة
  محاولة. النتائج منقّاة من الأسرار، ومحدودة بالمدى والصفوف المضبوطة في
  `FailureLimits`.

توصيات التعلّم من الإخفاقات (B91): تُشتق من الأنماط المتكررة (B90)، لا تُخزَّن.

* `recommendations` يحوّل كل نمط متكرر (مهارة + أداة + سبب) إلى توصية
  إرشادية ثابتة القواعد (لا نموذج ولا اختراع): نص النصيحة حسب السبب، ودليلها
  (العدد والتأثير وآخر ظهور والمعدل)، ومراجع السجلات الأصلية التي استندت
  إليها (`failure_ids` و`sources`)، ومفتاحها `key` (مهارة|أداة|سبب).
* التوصيات إرشادية فقط (`blocking` دائماً False): لا تمنع تنفيذاً ولا تغيّر
  مهارة ولا تحذف شيئاً من السجل.
* تسجيل أثر التوصية في الجدول الإضافي `failure_recommendation_feedback`
  (يُنشأ بـ CREATE TABLE IF NOT EXISTS ومفتاحه من الجدول نفسه، لا نظام موازٍ):
  - تلقائياً أثناء التنفيذ (`observe`): `avoided` إذا نُفّذت الأداة بنجاح بعد
    عرض التوصية، و`repeated` إذا فشلت بالسبب نفسه. هذه ملاحظة وليست إثباتاً
    للسببية.
  - يدوياً (`record_feedback`): `helped` أو `not_helped` من المستخدم.
  `feedback` في كل توصية يلخّص هذه التسجيلات (`effectiveness` معلومة فقط،
  ولا تُخفى بها توصية). حذف سجلات الإخفاق القديمة (B89) لا يمسّ هذا الجدول.

حلقة التعلّم من نتائج التنفيذ (B92): تربط كل توصية بما حدث بعد استخدامها.

* جدول إضافي `recommendation_outcomes` (للإلحاق فقط، يُنشأ في `ensure_tables`):
  صف واحد لكل (توصية، مهمة أو تشغيل، محاولة) عند انتهاء التنفيذ، يحمل الحكم
  (`verdict`) وحالة المهمة النهائية والدليل المسجَّل (نص النتيجة بعد تنقيته)
  ومراجع الإخفاقات. لا يُعدَّل ولا يُحذف من هذا الكود، ولا يُلمس
  `execution_failures` ولا التجارب ولا المهارات.
* الحكم يُستمدّ من خطوات التنفيذ المسجَّلة للأداة التي تخصّها التوصية، ولا
  يُفترض النجاح أبداً: `succeeded` (آخر تنفيذ للأداة نجح)، `failed_same`
  (فشل بالسبب نفسه)، `failed_other` (فشل بسبب مختلف: لا يُحسب لها ولا عليها)،
  `rejected` (رفض المستخدم أو انتهت مهلته: لا يُحسب)، `not_exercised` (لم تُنفَّذ
  الأداة أصلاً: لا دليل). المهمة التي لم تنتهِ بعد لا تُسجَّل.
* الموثوقية تُحسب من السجل عند كل قراءة (لا تُخزَّن): نافذة آخر 10 أدلة
  محسوبة، من أحكام `succeeded`/`failed_same` ومن تسجيل المستخدم
  (`helped`/`not_helped`). ملاحظات `observe` التلقائية لا تدخل الحساب كي لا
  تُحسب النتيجة نفسها مرتين. المستويات: `untested` و`experimental` (< 3 أدلة)
  و`unreliable` و`unstable` و`reliable` و`proven` بالعتبات نفسها لموثوقية المهارات.
* هذا ارتباط ملاحظ وليس إثباتاً للسببية: قد تنجح الأداة لسبب آخر.
* `best_tried` يسترجع أفضل التوصيات المجرَّبة (reliable أو proven) ذات الصلة
  بمهمة جديدة قبل التخطيط. إرشادي فقط: لا يمنع شيئاً ولا يعدّل مهارة، ولا
  يُخفي بقية التوصيات.

ملاحظة: نصوص الدروس (_LESSONS) نصوص تُعرض أثناء التشغيل وتُمرَّر إلى النموذج
وتعتمد عليها الاختبارات، لذلك بقيت كما هي ولم تُترجم.
"""
from __future__ import annotations

import os
import re
import sqlite3
import time
from dataclasses import dataclass, replace

from app.agent.integrations import redact

MAX_REASON_CHARS = 300
MAX_AGE_SECONDS = 90 * 86400   # الافتراضي القديم؛ المعتمد الآن FailureLimits
SCAN_ROWS = 500
MIN_GOAL_SIMILARITY = 0.34
# تحليل الأنماط (B90)
PATTERN_MIN_COUNT = 2        # أقل عدد مرات ليُعدّ الإخفاق متكرراً
PATTERN_RECENT_DAYS = 7      # "ظهر حديثاً": آخر ظهور خلال هذه المدة
PATTERN_MAX_REFS = 5         # أقصى مراجع سجلات أصلية لكل مجموعة
PATTERN_MAX_LIMIT = 20       # سقف عدد الأنماط المعادة
BRIEFING_MAX_CHARS = 1500    # سقف طول الملخص النصي للوكيل
# التوصيات (B91)
RECOMMENDATION_MAX_LIMIT = 10
RECOMMENDATION_BRIEFING_CHARS = 1500
FEEDBACK_NOTE_CHARS = 200
# نتيجة التسجيل: تلقائية (observe) أو من المستخدم (record_feedback).
AUTO_OUTCOMES = ("avoided", "repeated")
USER_OUTCOMES = ("helped", "not_helped")
_POSITIVE = ("avoided", "helped")
_NEGATIVE = ("repeated", "not_helped")
# حلقة التعلّم من النتائج (B92)
OUTCOME_VERDICTS = ("succeeded", "failed_same", "failed_other", "rejected",
                    "not_exercised")
EVIDENCE_CHARS = 200
OUTCOME_SCAN_ROWS = 1000     # أقصى صفوف نتائج تُقرأ في استدعاء واحد
OUTCOME_MAX_LIMIT = 100
TRIED_MAX_LIMIT = 10
TRIED_BRIEFING_CHARS = 1500
RELIABILITY_WINDOW = 10      # آخر كم دليلاً يُحسب
RELIABILITY_MIN = 3          # أقل من هذا: experimental
PROVEN_RATE, PROVEN_MIN = 0.9, 5
RELIABLE_RATE, UNSTABLE_RATE = 0.75, 0.5
_LEVEL_RANK = {"proven": 2, "reliable": 1}
# أدنى مدة احتفاظ مسموحة: تضمن ألا تُحذف السجلات الحديثة بسبب ضبط خاطئ.
MIN_RETENTION_DAYS = 7
MAX_RETENTION_DAYS = 3650


@dataclass(frozen=True)
class FailureLimits:
    """مدة الاحتفاظ وحدود الاسترجاع والحذف (كلها قابلة للضبط).

    متغيرات البيئة (تُقرأ عند كل استدعاء، والقيم غير الصالحة أو خارج المدى
    تُتجاهل): IDRICI_FAILURE_RETENTION_DAYS (7..3650)،
    IDRICI_FAILURE_SCAN_ROWS (1..2000)، IDRICI_FAILURE_RECENT_MAX (1..500)،
    IDRICI_FAILURE_SIMILAR_MAX (1..50)، IDRICI_FAILURE_PURGE_BATCH (1..5000).
    """

    retention_days: int = 90   # أقدم من ذلك: لا يُسترجع ويصلح للحذف
    scan_rows: int = 500       # أقصى صفوف تُقرأ للبحث عن المشابه
    recent_max: int = 100      # سقف نتائج `recent`
    similar_max: int = 10      # سقف مجموعات `similar`
    purge_batch: int = 500     # أقصى ما يحذفه استدعاء `purge_old` واحد

    @classmethod
    def from_env(cls) -> "FailureLimits":
        values = {}
        for field, low, high in (
            ("retention_days", MIN_RETENTION_DAYS, MAX_RETENTION_DAYS),
            ("scan_rows", 1, 2000), ("recent_max", 1, 500),
            ("similar_max", 1, 50), ("purge_batch", 1, 5000),
        ):
            raw = os.getenv(f"IDRICI_FAILURE_{field.upper()}")
            if raw is None or not raw.strip():
                continue
            try:
                value = int(raw.strip())
            except ValueError:
                continue
            if low <= value <= high:
                values[field] = value
        return replace(cls(), **values)

CAUSES = ("tool_unavailable", "bad_arguments", "auth", "not_found",
          "rate_limit", "unavailable", "unknown")

# (السبب، النمط) بترتيب الأولوية؛ أول تطابق يفوز.
_RULES = (
    ("tool_unavailable", r"not available|not connected|unknown tool"),
    ("bad_arguments", r"bad arguments|missing .*argument|unexpected keyword"
                      r"|unknown argument|must look like|invalid "),
    ("auth", r"\b40[13]\b|unauthori|forbidden|token|credential|permission"
             r"|not allowed"),
    ("not_found", r"\b404\b|not found"),
    ("rate_limit", r"\b429\b|rate.?limit|too many"),
    ("unavailable", r"\b50[0234]\b|timeout|timed out|unavailable"
                    r"|network error|connection"),
)

# نصائح التوصيات (B91): نص للنموذج، بالإنجليزية كبقية تعليماته. ثابتة حسب
# السبب؛ لا تُولَّد ولا يُخترع منها شيء.
_ADVICE = {
    "tool_unavailable": "Before relying on '{tool}', check that its "
                        "integration is connected. If it is not, plan an "
                        "alternative or tell the user it cannot run now; do "
                        "not plan steps that need it.",
    "bad_arguments": "Check the parameters of '{tool}' (names, required "
                     "values, formats) against its description and validate "
                     "the arguments in the plan before calling it.",
    "auth": "Check that the integration behind '{tool}' is connected and "
            "allowed to do this before calling it. Retrying unchanged will "
            "likely fail the same way: ask the user to reconnect or approve "
            "instead.",
    "not_found": "Verify the identifier or path for '{tool}' with a read "
                 "tool (list or search) before using it.",
    "rate_limit": "Space out calls to '{tool}', do not repeat the same call, "
                  "and wait before any retry.",
    "unavailable": "'{tool}' failed because the service was unreachable; it "
                   "may be temporary. Prefer a cheap read-only check first "
                   "and retry later instead of repeating at once.",
    "unknown": "'{tool}' keeps failing for a cause the error text does not "
               "identify. Read the original failure records, and tell the "
               "user honestly if it fails again instead of guessing.",
}

_LESSONS = {
    "tool_unavailable": "'{tool}' was not available (not connected). Do not "
                        "plan on it unless its integration is connected.",
    "bad_arguments": "'{tool}' was called with wrong or missing arguments. "
                     "Check its parameters before calling it.",
    "auth": "'{tool}' was refused (credentials or permissions). Check that "
            "its integration is connected and allowed before relying on "
            "it; retrying unchanged will likely fail the same way.",
    "not_found": "'{tool}' could not find what it was asked for. Verify the "
                 "identifier or path with a read tool first.",
    "rate_limit": "'{tool}' hit a rate limit. Wait before retrying and avoid "
                  "repeating the call.",
    "unavailable": "'{tool}' failed because the service was unreachable or "
                   "unavailable. This may be temporary; a later retry can "
                   "work.",
}


# ---------------------------------------------------------------- تنقية الأسرار
REDACTED = "[REDACTED]"
# أقصى طول يُفحص قبل التنقية: يحمي من نصوص ضخمة ويُبقي الكلفة محدودة.
MAX_SANITIZE_CHARS = 4000

# أسماء الحقول الحساسة (إنجليزية) كما تظهر قبل ":" أو "=" في الأخطاء.
_KEY_EN = (r"(?:passw(?:or)?d|passwd|passcode|passphrase|pwd|secret"
           r"|token|api[_\-\s]?key|apikey|access[_\-]?key|private[_\-]?key"
           r"|client[_\-]?secret|authorization|credentials?)")
# أسماء الحقول الحساسة (عربية).
_KEY_AR = (r"(?:كلمة\s*(?:ال)?(?:مرور|سر)|رمز\s*(?:ال)?(?:دخول|مرور|سري|وصول)"
           r"|مفتاح(?:\s*(?:ال)?(?:api|API|سري|خاص))?|توكن)")
# قيمة بعد الفاصل: نص بين علامتي اقتباس، أو كلمة (مسبوقة اختيارياً بنوع
# المصادقة مثل Bearer/Basic).
_VALUE = (r"(?:\[REDACTED\]|\"[^\"]*\"|'[^']*'|(?:(?:bearer|basic|digest|token)\s+)?"
          r"[^\s,;،&\"'}\]]+)")

# مفتاح = قيمة، "key": "value"، ?token=abc، Authorization: Bearer abc ...
_KEY_VALUE = re.compile(
    r"(?P<key>[\w.\-]*" + _KEY_EN + r"[\w.\-]*[\"']?\s*[:=]\s*)"
    r"(?P<val>" + _VALUE + ")",
    re.IGNORECASE)
# my password is hunter2 / كلمة المرور هي hunter2
_PASSWORD_IS = re.compile(
    r"(?P<key>\b(?:passw(?:or)?d|passwd|passcode|passphrase|pwd|secret)"
    r"\s+(?:is|was)\s+)(?P<val>" + _VALUE + ")", re.IGNORECASE)
_KEY_VALUE_AR = re.compile(
    r"(?P<key>" + _KEY_AR + r"\s*(?:[:=：]|هي|هو)\s*)(?P<val>" + _VALUE + ")",
    re.IGNORECASE)
# https://user:password@host
_URL_USERINFO = re.compile(r"(?P<key>\b[a-z][a-z0-9+.\-]*://[^\s:/@]+:)"
                           r"[^\s@/]+(?=@)", re.IGNORECASE)
# كتل المفاتيح الخاصة (PEM)، حتى لو قُطعت قبل سطر النهاية.
_PEM_BLOCK = re.compile(
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE "
    r"KEY-----|\Z)")
# رموز معروفة الشكل: JWT، مفاتيح AWS، Slack، GitLab، Stripe.
_KNOWN_TOKENS = re.compile(
    r"(eyJ[\w\-]{5,}\.[\w\-]{5,}\.[\w\-]*|\bAKIA[0-9A-Z]{16}\b"
    r"|xox[abprs]-[\w\-]+|glpat-[\w\-]+|\b[sr]k_(?:live|test)_\w+)")
# أي سلسلة طويلة من الحروف والأرقام تشبه مفتاحاً (32 حرفاً فأكثر).
_LONG_TOKEN = re.compile(r"(?<![\w\-])[A-Za-z0-9_\-]{32,}(?![\w\-])")
_UUID = re.compile(
    r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",
    re.IGNORECASE)


def _mask_value(m: re.Match) -> str:
    """يُبقي اسم الحقل ويُخفي قيمته (دون إخفائها مرتين)."""
    if REDACTED in m.group("val"):
        return m.group(0)
    return m.group("key") + REDACTED


def _mask_long(m: re.Match) -> str:
    # معرّف UUID عادي ليس سراً؛ نُبقيه ليبقى الإخفاق قابلاً للتتبّع.
    return m.group(0) if _UUID.fullmatch(m.group(0)) else REDACTED


def sanitize_secrets(text) -> str:
    """التنقية المركزية للأسرار: تُخفي كلمات المرور ومفاتيح API والرموز.

    تجمع بين `redact` (قيم المتغيّرات السرية المضبوطة وأشكال الرموز المعروفة)
    وأنماط إضافية: `مفتاح=قيمة`، وJSON، ومعاملات الرابط، وبيانات الدخول داخل
    الرابط، وكتل PEM، وJWT، والسلاسل الطويلة. تعيد دائماً نصاً (لا تُطلق
    استثناءً)، وتطبيقها مرتين يعطي النتيجة نفسها."""
    if text is None:
        return ""
    text = str(text)[:MAX_SANITIZE_CHARS]
    text = redact(text)
    text = _PEM_BLOCK.sub(REDACTED, text)
    text = _URL_USERINFO.sub(lambda m: m.group("key") + REDACTED, text)
    text = _KEY_VALUE.sub(_mask_value, text)
    text = _PASSWORD_IS.sub(_mask_value, text)
    text = _KEY_VALUE_AR.sub(_mask_value, text)
    text = _KNOWN_TOKENS.sub(REDACTED, text)
    return _LONG_TOKEN.sub(_mask_long, text)


# الحقول النصية التي تُنقّى عند التخزين وعند القراءة.
_TEXT_FIELDS = ("tool", "kind", "reason", "task_goal", "skill_name",
                "lesson")


def _clean_row(row: dict) -> dict:
    """نسخة من الصف بعد تنقية حقوله النصية (يشمل الصفوف المخزّنة قديماً)."""
    for name in _TEXT_FIELDS:
        if isinstance(row.get(name), str):
            row[name] = sanitize_secrets(row[name])
    return row


def ensure_tables(conn: sqlite3.Connection) -> None:
    # B91: أثر التوصيات. جدول إضافي مرتبط بمفتاح الإخفاق نفسه (مهارة|أداة|سبب).
    conn.execute(
        "CREATE TABLE IF NOT EXISTS failure_recommendation_feedback ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "rec_key TEXT NOT NULL,"
        "outcome TEXT NOT NULL CHECK(outcome IN "
        "('avoided','repeated','helped','not_helped')),"
        "source TEXT NOT NULL CHECK(source IN ('auto','user')),"
        "task_id TEXT,"
        "note TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_failure_rec_feedback_owner "
        "ON failure_recommendation_feedback(owner_id, rec_key)"
    )
    # B92: نتيجة التنفيذ اللاحق لكل توصية استُخدمت في مهمة. للإلحاق فقط.
    conn.execute(
        "CREATE TABLE IF NOT EXISTS recommendation_outcomes ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "rec_key TEXT NOT NULL,"
        "source TEXT NOT NULL CHECK(source IN ('skill_run','agent_task')),"
        "source_id TEXT NOT NULL,"
        "attempt INTEGER NOT NULL DEFAULT 1,"
        "task_id TEXT,"
        "task_goal TEXT NOT NULL DEFAULT '',"
        "skill_id INTEGER,"
        "skill_name TEXT NOT NULL DEFAULT '',"
        "tool TEXT NOT NULL,"
        "cause TEXT NOT NULL,"
        "verdict TEXT NOT NULL CHECK(verdict IN ('succeeded','failed_same',"
        "'failed_other','rejected','not_exercised')),"
        "task_status TEXT NOT NULL DEFAULT '',"
        "evidence TEXT NOT NULL DEFAULT '',"
        "failure_ids TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL,"
        "UNIQUE(owner_id, rec_key, source, source_id, attempt))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_rec_outcomes_owner "
        "ON recommendation_outcomes(owner_id, rec_key, id)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS execution_failures ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "source TEXT NOT NULL CHECK(source IN ('skill_run','agent_task')),"
        "source_id TEXT NOT NULL,"
        "task_id TEXT,"
        "task_goal TEXT NOT NULL DEFAULT '',"
        "skill_id INTEGER,"
        "skill_version INTEGER,"
        "skill_name TEXT NOT NULL DEFAULT '',"
        "step INTEGER,"
        "tool TEXT NOT NULL,"
        "kind TEXT NOT NULL,"
        "reason TEXT NOT NULL DEFAULT '',"
        "cause TEXT NOT NULL,"
        "lesson TEXT NOT NULL DEFAULT '',"
        "experience_id INTEGER,"
        "created REAL NOT NULL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_execution_failures_owner "
        "ON execution_failures(owner_id, id)"
    )


def reliability_level(events: list[bool]) -> str:
    """مستوى موثوقية توصية من أدلتها (الأقدم أولاً؛ True = نجاح). النافذة آخر
    `RELIABILITY_WINDOW` دليلاً. دون أدلة لا يُفترض شيء: `untested`."""
    window = events[-RELIABILITY_WINDOW:]
    n = len(window)
    if n == 0:
        return "untested"
    if n < RELIABILITY_MIN:
        return "experimental"
    rate = sum(window) / n
    if not window[-1] and not window[-2]:
        return "unreliable"   # آخر دليلين فشلان
    if rate >= PROVEN_RATE and n >= PROVEN_MIN and window[-1]:
        return "proven"
    if rate >= RELIABLE_RATE:
        return "reliable"
    if rate >= UNSTABLE_RATE:
        return "unstable"
    return "unreliable"


def evaluate_usage(rec: dict, steps: list[dict]) -> tuple[str, str]:
    """(الحكم، الدليل) لتوصية بعد انتهاء التنفيذ، من خطوات الأداة المسجَّلة
    فقط: آخر تنفيذ للأداة هو الحاسم. لا يُفترض النجاح: أداة لم تُنفَّذ =
    `not_exercised`. الخطوات المتخطّاة (`skipped`) لا تُحسب."""
    tool = rec.get("tool")
    mine = [s for s in steps or ()
            if s.get("tool") == tool and s.get("status") != "skipped"]
    if not mine:
        return "not_exercised", ""
    last = mine[-1]
    full = sanitize_secrets(last.get("result", ""))
    text = full[:EVIDENCE_CHARS]
    status = last.get("status")
    if status == "ok":
        return "succeeded", text
    if status == "failed":   # التصنيف على النص الكامل لا المقصوص
        same = classify(str(tool), full)[0] == rec.get("cause")
        return ("failed_same" if same else "failed_other"), text
    return "rejected", text


def classify(tool: str, reason: str) -> tuple[str, str]:
    """(السبب، الدرس). الدرس "" عندما لا يُعرف السبب."""
    text = (reason or "").lower()
    for cause, pattern in _RULES:
        if re.search(pattern, text):
            return cause, _LESSONS[cause].format(tool=tool)
    return "unknown", ""


class FailureLog:
    def __init__(self, store, limits: FailureLimits | None = None) -> None:
        self.store = store
        self._limits = limits  # None: تُقرأ من البيئة عند كل استدعاء

    @property
    def limits(self) -> FailureLimits:
        return self._limits or FailureLimits.from_env()

    # ------------------------------------------------------------ تسجيل
    def record(self, owner_id: str, *, source: str, source_id: str,
               tool: str, reason: str, kind: str = "step_failed",
               step: int | None = None, task_id: str | None = None,
               task_goal: str = "", skill_id: int | None = None,
               skill_version: int | None = None, skill_name: str = "",
               experience_id: int | None = None) -> dict | None:
        """يخزّن خطوة فاشلة واحدة. لا يُطلق استثناءً أبداً: التعلّم يجب ألا
        يكسر التنفيذ. كل النصوص تُنقّى هنا من الأسرار (كلمات المرور ومفاتيح
        API والرموز) قبل التخزين، فلا يعتمد الأمان على أن المستدعي نقّاها."""
        try:
            owner_id = self.store._validate_owner_id(owner_id)
            # التنقية أولاً ثم القصّ: القصّ أولاً قد يترك جزءاً من السر.
            tool = sanitize_secrets(tool)
            kind = sanitize_secrets(kind)
            reason = sanitize_secrets(reason)[:MAX_REASON_CHARS]
            task_goal = sanitize_secrets(task_goal)
            skill_name = sanitize_secrets(skill_name)
            cause, lesson = classify(tool, reason)
            conn = self.store._conn()
            try:
                with conn:
                    new_id = conn.execute(
                        "INSERT INTO execution_failures (owner_id, source,"
                        " source_id, task_id, task_goal, skill_id,"
                        " skill_version, skill_name, step, tool, kind,"
                        " reason, cause, lesson, experience_id, created)"
                        " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        (owner_id, source, source_id, task_id,
                         task_goal[:300], skill_id, skill_version,
                         skill_name[:120], step, tool, kind, reason,
                         cause, lesson, experience_id, time.time())
                    ).lastrowid
            finally:
                conn.close()
            return {"id": new_id, "cause": cause, "lesson": lesson}
        except (ValueError, sqlite3.Error):
            return None

    # -------------------------------------------------------------- قراءة
    def recent(self, owner_id: str, limit: int = 20) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        try:
            limit = int(limit)
        except (TypeError, ValueError):
            limit = 20
        # سقف صلب: لا يُحمَّل أكثر من الحد المضبوط مهما طُلب.
        limit = max(1, min(limit, self.limits.recent_max))
        conn = self.store._conn()
        try:
            rows = conn.execute(
                "SELECT * FROM execution_failures WHERE owner_id = ? "
                "ORDER BY id DESC LIMIT ?", (owner_id, limit)).fetchall()
        finally:
            conn.close()
        # تنقية عند القراءة أيضاً: صفوف قديمة قد تحوي أسراراً خُزّنت سابقاً.
        return [_clean_row(dict(r)) for r in rows]

    def similar(self, owner_id: str, goal: str = "",
                skill_id: int | None = None, tools=(),
                limit: int = 3) -> list[dict]:
        """إخفاقات سابقة تشبه مهمة أو خطة جديدة: المهارة نفسها، أو أداة
        تستخدمها الخطة، أو نص مهمة مشابه. مجمّعة حسب (المهارة، الأداة،
        السبب)؛ قراءة فقط، والنتائج منقّاة من الأسرار."""
        from app.agent.memory import MemoryStore, tokens  # استيراد متأخر: تجنّباً للدوران

        owner_id = self.store._validate_owner_id(owner_id)
        lim = self.limits
        wanted = tokens(goal or "")
        tools = set(tools or ())
        conn = self.store._conn()
        try:
            rows = conn.execute(
                "SELECT * FROM execution_failures WHERE owner_id = ? AND "
                "created > ? ORDER BY id DESC LIMIT ?",
                (owner_id, time.time() - lim.retention_days * 86400,
                 lim.scan_rows)).fetchall()
        finally:
            conn.close()
        groups: dict[tuple, dict] = {}
        for r in rows:  # الأحدث أولاً
            r = _clean_row(dict(r))
            sim = (MemoryStore._score_text(wanted, r["task_goal"])
                   / len(wanted)) if wanted and r["task_goal"] else 0.0
            same_skill = skill_id is not None and r["skill_id"] == skill_id
            tool_used = r["tool"] in tools
            if sim < MIN_GOAL_SIMILARITY and not same_skill \
                    and not tool_used:
                continue
            score = round(sim + (1.0 if same_skill else 0)
                          + (0.5 if tool_used else 0), 3)
            key = (r["skill_id"], r["tool"], r["cause"])
            g = groups.get(key)
            if g is None:
                g = groups[key] = {
                    "tool": r["tool"], "cause": r["cause"],
                    "lesson": r["lesson"], "step": r["step"],
                    "skill_id": r["skill_id"],
                    "skill_name": r["skill_name"],
                    "task_goal": r["task_goal"], "reason": r["reason"],
                    "count": 0, "last_seen": r["created"], "score": score,
                    "sources": []}
            g["count"] += 1
            g["score"] = max(g["score"], score)
            for src in (f"{r['source']}:{r['source_id']}",
                        f"experience:{r['experience_id']}"
                        if r["experience_id"] else None):
                if src and src not in g["sources"] and \
                        len(g["sources"]) < 4:
                    g["sources"].append(src)
        ranked = sorted(groups.values(),
                        key=lambda g: (g["score"], g["last_seen"]),
                        reverse=True)
        return ranked[:max(0, min(int(limit), lim.similar_max))]

    # ------------------------------------------------------ أنماط متكررة
    def patterns(self, owner_id: str, goal: str = "",
                 skill_id: int | None = None, tools=(),
                 min_count: int = PATTERN_MIN_COUNT, limit: int = 5,
                 now: float | None = None) -> list[dict]:
        """الإخفاقات المتكررة مجمّعة حسب (المهارة، الأداة، السبب).

        بلا `goal` و`skill_id` و`tools` تُعاد أنماط المالك كلها؛ ومعها تُعاد
        الأنماط ذات الصلة فقط (المهارة نفسها، أو أداة تستخدمها الخطة، أو نص
        مهمة مشابه). قراءة فقط، ومحدودة بـ `scan_rows` ومدة الاحتفاظ."""
        from app.agent.memory import MemoryStore, tokens  # استيراد متأخر

        owner_id = self.store._validate_owner_id(owner_id)
        lim = self.limits
        now = time.time() if now is None else float(now)
        try:
            min_count = max(1, int(min_count))
        except (TypeError, ValueError):
            min_count = PATTERN_MIN_COUNT
        try:
            limit = int(limit)
        except (TypeError, ValueError):
            limit = 5
        limit = max(0, min(limit, PATTERN_MAX_LIMIT))
        wanted = tokens(goal or "")
        tools = set(tools or ())
        filtered = bool(wanted or skill_id is not None or tools)
        conn = self.store._conn()
        try:
            rows = conn.execute(
                "SELECT * FROM execution_failures WHERE owner_id = ? AND "
                "created > ? ORDER BY id DESC LIMIT ?",
                (owner_id, now - lim.retention_days * 86400,
                 lim.scan_rows)).fetchall()
        finally:
            conn.close()
        total = len(rows)
        groups: dict[tuple, dict] = {}
        for r in rows:  # الأحدث أولاً
            r = _clean_row(dict(r))
            sim = (MemoryStore._score_text(wanted, r["task_goal"])
                   / len(wanted)) if wanted and r["task_goal"] else 0.0
            same_skill = skill_id is not None and r["skill_id"] == skill_id
            tool_used = r["tool"] in tools
            if filtered and sim < MIN_GOAL_SIMILARITY and not same_skill \
                    and not tool_used:
                continue
            key = (r["skill_id"], r["tool"], r["cause"])
            g = groups.get(key)
            if g is None:
                g = groups[key] = {
                    "skill_id": r["skill_id"], "skill_name": r["skill_name"],
                    "tool": r["tool"], "cause": r["cause"],
                    "lesson": r["lesson"], "step": r["step"],
                    "reason": r["reason"], "count": 0,
                    "first_seen": r["created"], "last_seen": r["created"],
                    "failure_ids": [], "sources": [], "_affected": set()}
            g["count"] += 1
            g["first_seen"] = min(g["first_seen"], r["created"])
            g["last_seen"] = max(g["last_seen"], r["created"])
            g["_affected"].add(r["task_id"] or f"{r['source']}:"
                               f"{r['source_id']}")
            if len(g["failure_ids"]) < PATTERN_MAX_REFS:
                g["failure_ids"].append(r["id"])
            for src in (f"{r['source']}:{r['source_id']}",
                        f"experience:{r['experience_id']}"
                        if r["experience_id"] else None):
                if src and src not in g["sources"] and \
                        len(g["sources"]) < PATTERN_MAX_REFS:
                    g["sources"].append(src)
        out = []
        for g in groups.values():
            if g["count"] < min_count:
                continue
            g["affected"] = len(g.pop("_affected"))
            span_days = max((now - g["first_seen"]) / 86400, 1.0)
            g["per_week"] = round(g["count"] / span_days * 7, 2)
            g["share"] = round(g["count"] / total, 3) if total else 0.0
            g["recent"] = (now - g["last_seen"]
                           <= PATTERN_RECENT_DAYS * 86400)
            out.append(g)
        out.sort(key=lambda g: (g["affected"], g["count"], g["last_seen"]),
                 reverse=True)
        return out[:limit]

    @staticmethod
    def briefing(patterns: list[dict]) -> str:
        """ملخص نصي قصير للأنماط (للوكيل). النص الذي يخصّ النموذج بالإنجليزية
        كبقية تعليمات النموذج؛ فارغ إن لم توجد أنماط."""
        lines = []
        for i, p in enumerate(patterns, 1):
            where = (f" in skill '{p['skill_name']}'"
                     if p.get("skill_name") else "")
            lesson = f" Lesson: {p['lesson']}" if p.get("lesson") else ""
            lines.append(
                f"{i}. tool '{p['tool']}'{where}: {p['cause']}, "
                f"{p['count']} failures across {p['affected']} task(s), "
                f"about {p['per_week']}/week, last seen "
                f"{time.strftime('%Y-%m-%d', time.gmtime(p['last_seen']))}"
                f"{' (recent)' if p.get('recent') else ''}."
                f"{lesson} Records: "
                + ", ".join(f"failure:{n}" for n in p["failure_ids"][:3]))
        return "\n".join(lines)[:BRIEFING_MAX_CHARS]

    # ----------------------------------------------------------- توصيات
    @staticmethod
    def recommendation_key(skill_id, tool: str, cause: str) -> str:
        """مفتاح ثابت للتوصية: مهارة|أداة|سبب (0 = بلا مهارة)."""
        tool = str(tool).replace("|", "/")
        return f"{int(skill_id or 0)}|{tool}|{cause}"

    def _feedback_stats(self, owner_id: str, keys: list[str]) -> dict:
        stats = {k: {"avoided": 0, "repeated": 0, "helped": 0,
                     "not_helped": 0} for k in keys}
        if not keys:
            return stats
        conn = self.store._conn()
        try:
            marks = ",".join("?" * len(keys))
            for key, outcome, n in conn.execute(
                    "SELECT rec_key, outcome, COUNT(*) FROM "
                    "failure_recommendation_feedback WHERE owner_id = ? "
                    f"AND rec_key IN ({marks}) GROUP BY rec_key, outcome",
                    (owner_id, *keys)).fetchall():
                stats[key][outcome] = n
        finally:
            conn.close()
        for st in stats.values():
            pos = sum(st[o] for o in _POSITIVE)
            neg = sum(st[o] for o in _NEGATIVE)
            st["effectiveness"] = (round(pos / (pos + neg), 2)
                                   if pos + neg else None)
        return stats

    def recommendations(self, owner_id: str, goal: str = "",
                        skill_id: int | None = None, tools=(),
                        min_count: int = PATTERN_MIN_COUNT, limit: int = 5,
                        now: float | None = None) -> list[dict]:
        """توصيات إرشادية مشتقة من الأنماط المتكررة، مع مراجع إخفاقاتها.

        لكل توصية: `key` و`tool` و`skill_id` و`skill_name` و`cause` و`advice`
        و`evidence` (العدد والتأثير وأول وآخر ظهور والمعدل) و`failure_ids`
        و`sources` (السجلات الأصلية) و`feedback` (أثرها المسجَّل). قراءة فقط،
        و`blocking` دائماً False: لا تمنع تنفيذاً ولا تغيّر مهارة."""
        try:
            limit = max(0, min(int(limit), RECOMMENDATION_MAX_LIMIT))
        except (TypeError, ValueError):
            limit = 5
        found = self.patterns(owner_id, goal, skill_id, tools,
                              min_count=min_count, limit=limit, now=now)
        keys = [self.recommendation_key(p["skill_id"], p["tool"],
                                        p["cause"]) for p in found]
        owner_id = self.store._validate_owner_id(owner_id)
        stats = self._feedback_stats(owner_id, keys)
        records = self._track_records(owner_id, keys)
        out = []
        for key, p in zip(keys, found):
            out.append({
                "key": key, "tool": p["tool"], "skill_id": p["skill_id"],
                "skill_name": p["skill_name"], "cause": p["cause"],
                "advice": _ADVICE.get(p["cause"], _ADVICE["unknown"]
                                      ).format(tool=p["tool"]),
                "evidence": {k: p[k] for k in (
                    "count", "affected", "first_seen", "last_seen",
                    "per_week", "recent")},
                "failure_ids": p["failure_ids"], "sources": p["sources"],
                "feedback": stats[key], "track_record": records[key],
                "blocking": False})
        return out

    @staticmethod
    def recommendations_briefing(recs: list[dict]) -> str:
        """ملخص نصي قصير للتوصيات (للوكيل) مع مراجع السجلات؛ فارغ إن لم
        توجد توصيات."""
        lines = []
        for i, r in enumerate(recs, 1):
            ev, fb = r["evidence"], r["feedback"]
            where = (f" in skill '{r['skill_name']}'"
                     if r.get("skill_name") else "")
            used = ""
            if fb.get("effectiveness") is not None:
                total = sum(fb[o] for o in _POSITIVE + _NEGATIVE)
                used = (f" Past effect: {fb['effectiveness']:.0%} of "
                        f"{total} recorded use(s) went well.")
            tr = r.get("track_record") or {}
            tried = (f" Track record: {tr['level']} ({tr['successes']} ok, "
                     f"{tr['failures']} failed when tried)."
                     if tr.get("counted") else "")
            lines.append(
                f"{i}. [{r['key']}] tool '{r['tool']}'{where} "
                f"({r['cause']}, {ev['count']} failures): {r['advice']}"
                f"{used}{tried} Based on: "
                + ", ".join(f"failure:{n}" for n in r["failure_ids"][:3]))
        return "\n".join(lines)[:RECOMMENDATION_BRIEFING_CHARS]

    def record_feedback(self, owner_id: str, key: str, outcome: str, *,
                        source: str = "user", task_id: str | None = None,
                        note: str = "") -> dict:
        """يسجّل أثر توصية. المستخدم: helped أو not_helped؛ التلقائي
        (observe): avoided أو repeated. يُطلق ValueError لمفتاح أو نتيجة غير
        صالحين أو لتوصية لا إخفاق لها لدى المالك. تسجيل متكرر لمهمة واحدة
        بالنتيجة نفسها لا يُضاف مرتين."""
        owner_id = self.store._validate_owner_id(owner_id)
        allowed = AUTO_OUTCOMES if source == "auto" else USER_OUTCOMES
        if source not in ("auto", "user") or outcome not in allowed:
            raise ValueError("Invalid outcome")
        parts = str(key).split("|")
        if (len(parts) != 3 or not parts[0].isdigit() or not parts[1]
                or len(parts[1]) > 100 or parts[2] not in CAUSES):
            raise ValueError("Invalid recommendation key")
        skill_id, tool, cause = int(parts[0]), parts[1], parts[2]
        note = sanitize_secrets(note)[:FEEDBACK_NOTE_CHARS]
        task_id = str(task_id)[:64] if task_id else None
        conn = self.store._conn()
        try:
            with conn:
                if not conn.execute(
                        "SELECT 1 FROM execution_failures WHERE owner_id = ?"
                        " AND tool = ? AND cause = ? AND "
                        "COALESCE(skill_id, 0) = ? LIMIT 1",
                        (owner_id, tool, cause, skill_id)).fetchone():
                    raise ValueError("No failure matches this recommendation")
                if task_id and conn.execute(
                        "SELECT 1 FROM failure_recommendation_feedback WHERE"
                        " owner_id = ? AND rec_key = ? AND task_id = ? AND "
                        "outcome = ?", (owner_id, key, task_id,
                                        outcome)).fetchone():
                    return {"recorded": False, "key": key,
                            "outcome": outcome}
                conn.execute(
                    "INSERT INTO failure_recommendation_feedback (owner_id,"
                    " rec_key, outcome, source, task_id, note, created)"
                    " VALUES (?,?,?,?,?,?,?)",
                    (owner_id, key, outcome, source, task_id, note,
                     time.time()))
        finally:
            conn.close()
        return {"recorded": True, "key": key, "outcome": outcome}

    def observe(self, owner_id: str, task_id: str | None, recs: list[dict],
                tool: str, ok: bool, reason: str = "") -> int:
        """تسجيل تلقائي عند تنفيذ أداة سبق أن عُرضت لها توصية: `avoided` إن
        نجحت، و`repeated` إن فشلت بسبب التوصية نفسه (سبب مختلف: لا شيء).
        لا يُطلق استثناءً أبداً؛ يعيد عدد التسجيلات الجديدة."""
        added = 0
        try:
            cause = None if ok else classify(tool, sanitize_secrets(reason))[0]
            for r in recs or ():
                if r.get("tool") != tool:
                    continue
                outcome = ("avoided" if ok else
                           "repeated" if cause == r.get("cause") else None)
                if outcome is None:
                    continue
                if self.record_feedback(owner_id, r["key"], outcome,
                                        source="auto",
                                        task_id=task_id)["recorded"]:
                    added += 1
        except (ValueError, KeyError, sqlite3.Error):
            pass
        return added

    # ------------------------------------- نتائج التنفيذ وموثوقية التوصيات (B92)
    def conclude(self, owner_id: str, *, source: str, source_id: str,
                 recs: list[dict], steps: list[dict], task_status: str,
                 attempt: int = 1, task_id: str | None = None,
                 task_goal: str = "") -> int:
        """يربط كل توصية عُرضت بنتيجة تنفيذها بعد انتهاء المهمة أو التشغيل.

        يُستدعى مرة عند الانتهاء (`done`/`failed`/`stopped`)؛ التكرار لا
        يضيف صفاً ثانياً (UNIQUE + INSERT OR IGNORE). لا يُطلق استثناءً أبداً
        ولا يؤثر في التنفيذ. يعيد عدد الصفوف الجديدة."""
        added = 0
        try:
            owner_id = self.store._validate_owner_id(owner_id)
            if source not in ("agent_task", "skill_run"):
                return 0
            goal = sanitize_secrets(task_goal)[:300]
            conn = self.store._conn()
            try:
                with conn:
                    seen = set()
                    for rec in recs or ():
                        key = rec.get("key")
                        if not key or key in seen:
                            continue
                        seen.add(key)
                        verdict, evidence = evaluate_usage(rec, steps)
                        added += conn.execute(
                            "INSERT OR IGNORE INTO recommendation_outcomes ("
                            "owner_id, rec_key, source, source_id, attempt,"
                            " task_id, task_goal, skill_id, skill_name, tool,"
                            " cause, verdict, task_status, evidence,"
                            " failure_ids, created) VALUES "
                            "(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                            (owner_id, key, source, str(source_id)[:64],
                             int(attempt), str(task_id)[:64] if task_id
                             else None, goal, rec.get("skill_id"),
                             sanitize_secrets(rec.get("skill_name", ""))[:120],
                             sanitize_secrets(rec.get("tool", "")),
                             rec.get("cause", "unknown"), verdict,
                             str(task_status)[:20], evidence,
                             ",".join(str(n) for n in
                                      (rec.get("failure_ids") or [])[:5]),
                             time.time())).rowcount
            finally:
                conn.close()
        except (ValueError, KeyError, TypeError, AttributeError,
                sqlite3.Error):
            pass
        return added

    def _events(self, owner_id: str, keys: list[str]) -> dict:
        """أدلة كل مفتاح مرتبة زمنياً (الأقدم أولاً): `(وقت، نجاح؟)` من أحكام
        التنفيذ المحسوبة (succeeded/failed_same) ومن تسجيل المستخدم. ملاحظات
        `observe` التلقائية لا تُحسب هنا لأن حكم التنفيذ يغطيها."""
        events: dict[str, list] = {k: [] for k in keys}
        if not keys:
            return events
        marks = ",".join("?" * len(keys))
        conn = self.store._conn()
        try:
            for key, verdict, created in conn.execute(
                    "SELECT rec_key, verdict, created FROM "
                    "recommendation_outcomes WHERE owner_id = ? AND "
                    f"rec_key IN ({marks}) AND verdict IN "
                    "('succeeded','failed_same')", (owner_id, *keys)):
                events[key].append((created, verdict == "succeeded"))
            for key, outcome, created in conn.execute(
                    "SELECT rec_key, outcome, created FROM "
                    "failure_recommendation_feedback WHERE owner_id = ? AND "
                    f"rec_key IN ({marks}) AND source = 'user'",
                    (owner_id, *keys)):
                events[key].append((created, outcome == "helped"))
        finally:
            conn.close()
        for lst in events.values():
            lst.sort(key=lambda e: e[0])
        return events

    def _track_records(self, owner_id: str, keys: list[str]) -> dict:
        """سجل التجربة لكل مفتاح: المستوى والعدّادات وآخر نتيجة، مشتقّ من
        الجدولين في كل استدعاء (لا يُخزَّن)."""
        events = self._events(owner_id, keys)
        out = {}
        last_rows: dict = {}
        if keys:
            marks = ",".join("?" * len(keys))
            conn = self.store._conn()
            try:
                for key, verdict, status, created in conn.execute(
                        "SELECT rec_key, verdict, task_status, created FROM "
                        "recommendation_outcomes WHERE owner_id = ? AND "
                        f"rec_key IN ({marks}) ORDER BY id", (owner_id,
                                                              *keys)):
                    n = last_rows.setdefault(key, {"shown": 0})
                    n["shown"] += 1
                    n.update(last_verdict=verdict, last_task_status=status,
                             last_used=created)
            finally:
                conn.close()
        for key in keys:
            flags = [ok for _, ok in events[key]]
            window = flags[-RELIABILITY_WINDOW:]
            info = last_rows.get(key, {})
            out[key] = {
                "level": reliability_level(flags),
                "counted": len(window),
                "successes": sum(window),
                "failures": len(window) - sum(window),
                "success_rate": (round(sum(window) / len(window), 3)
                                 if window else None),
                "times_shown": info.get("shown", 0),
                "last_verdict": info.get("last_verdict"),
                "last_task_status": info.get("last_task_status"),
                "last_used": info.get("last_used"),
            }
        return out

    def track_record(self, owner_id: str, key: str) -> dict:
        """سجل التجربة لتوصية واحدة (قراءة فقط)."""
        owner_id = self.store._validate_owner_id(owner_id)
        return self._track_records(owner_id, [str(key)])[str(key)]

    def outcomes(self, owner_id: str, key: str | None = None,
                 limit: int = 20) -> list[dict]:
        """نتائج التنفيذ المسجَّلة (الأحدث أولاً) للمراجعة والرجوع إلى الأصل.
        قراءة فقط، منقّاة، وبسقف صلب."""
        owner_id = self.store._validate_owner_id(owner_id)
        try:
            limit = max(1, min(int(limit), OUTCOME_MAX_LIMIT))
        except (TypeError, ValueError):
            limit = 20
        sql, args = ("SELECT * FROM recommendation_outcomes WHERE "
                     "owner_id = ?"), [owner_id]
        if key:
            sql, args = sql + " AND rec_key = ?", args + [str(key)]
        conn = self.store._conn()
        try:
            rows = conn.execute(sql + " ORDER BY id DESC LIMIT ?",
                                (*args, limit)).fetchall()
        finally:
            conn.close()
        return [_clean_row(dict(r)) for r in rows]

    def best_tried(self, owner_id: str, goal: str = "",
                   skill_id: int | None = None, tools=(), limit: int = 3,
                   now: float | None = None) -> list[dict]:
        """أفضل التوصيات المجرَّبة ذات الصلة بمهمة جديدة (يستدعيها الوكيل قبل
        التخطيط): مستواها `reliable` أو `proven` فقط، بالأفضل أولاً (المستوى ثم
        نسبة النجاح ثم عدد الأدلة ثم الأحدث). الصلة: المهارة نفسها أو أداة
        تستخدمها الخطة أو نص مهمة مشابه. إرشادية (`blocking` False)، قراءة فقط،
        ولا تعتمد على بقاء سجلات الإخفاق الأصلية."""
        from app.agent.memory import MemoryStore, tokens  # استيراد متأخر

        owner_id = self.store._validate_owner_id(owner_id)
        now = time.time() if now is None else float(now)
        try:
            limit = max(0, min(int(limit), TRIED_MAX_LIMIT))
        except (TypeError, ValueError):
            limit = 3
        wanted = tokens(goal or "")
        tools = set(tools or ())
        filtered = bool(wanted or skill_id is not None or tools)
        conn = self.store._conn()
        try:
            rows = conn.execute(
                "SELECT * FROM recommendation_outcomes WHERE owner_id = ? "
                "AND created > ? ORDER BY id DESC LIMIT ?",
                (owner_id, now - self.limits.retention_days * 86400,
                 OUTCOME_SCAN_ROWS)).fetchall()
        finally:
            conn.close()
        groups: dict[str, dict] = {}
        for r in rows:  # الأحدث أولاً
            r = _clean_row(dict(r))
            sim = (MemoryStore._score_text(wanted, r["task_goal"])
                   / len(wanted)) if wanted and r["task_goal"] else 0.0
            same_skill = skill_id is not None and r["skill_id"] == skill_id
            if filtered and sim < MIN_GOAL_SIMILARITY and not same_skill \
                    and r["tool"] not in tools:
                continue
            g = groups.get(r["rec_key"])
            if g is None:
                g = groups[r["rec_key"]] = {
                    "key": r["rec_key"], "tool": r["tool"],
                    "skill_id": r["skill_id"],
                    "skill_name": r["skill_name"], "cause": r["cause"],
                    "outcome_ids": [], "sources": [], "failure_ids": []}
            if len(g["outcome_ids"]) < PATTERN_MAX_REFS:
                g["outcome_ids"].append(r["id"])
            src = f"{r['source']}:{r['source_id']}"
            if src not in g["sources"] and \
                    len(g["sources"]) < PATTERN_MAX_REFS:
                g["sources"].append(src)
            for n in r["failure_ids"].split(","):
                if n.isdigit() and int(n) not in g["failure_ids"] and \
                        len(g["failure_ids"]) < PATTERN_MAX_REFS:
                    g["failure_ids"].append(int(n))
        keys = list(groups)
        records = self._track_records(owner_id, keys)
        ranked = []
        for key in keys:
            tr = records[key]
            if tr["level"] not in _LEVEL_RANK:
                continue
            g = groups[key]
            g["advice"] = _ADVICE.get(g["cause"], _ADVICE["unknown"]
                                      ).format(tool=g["tool"])
            g["track_record"], g["blocking"] = tr, False
            ranked.append(g)
        ranked.sort(key=lambda g: (
            _LEVEL_RANK[g["track_record"]["level"]],
            g["track_record"]["success_rate"], g["track_record"]["counted"],
            g["track_record"]["last_used"] or 0), reverse=True)
        return ranked[:limit]

    @staticmethod
    def tried_briefing(recs: list[dict]) -> str:
        """ملخص نصي لأفضل التوصيات المجرَّبة (للوكيل)؛ فارغ إن لم توجد."""
        lines = []
        for i, r in enumerate(recs, 1):
            tr = r["track_record"]
            where = (f" in skill '{r['skill_name']}'"
                     if r.get("skill_name") else "")
            lines.append(
                f"{i}. [{r['key']}] tool '{r['tool']}'{where} "
                f"({r['cause']}): {r['advice']} Track record: {tr['level']}, "
                f"{tr['successes']} of {tr['counted']} recorded uses went "
                f"well. Based on: "
                + ", ".join(r["sources"][:3]))
        return "\n".join(lines)[:TRIED_BRIEFING_CHARS]

    # ------------------------------------------------------------ تنظيف
    # شرط الحماية: السجل يشير إلى تجربة قيد المراجعة (فئتها proposed)، أو إلى
    # تجربة قيد الاسترجاع (استُرجعت منذ بداية مدة الاحتفاظ). القراءة فقط من
    # جدولي التجارب وإحصاءات الاسترجاع.
    _PROTECTED = (
        "(EXISTS (SELECT 1 FROM experiences e"
        " WHERE e.id = f.experience_id AND e.owner_id = f.owner_id"
        " AND e.category = 'proposed')"
        " OR EXISTS (SELECT 1 FROM recall_stats r"
        " WHERE r.owner_id = f.owner_id AND r.kind = 'experience'"
        " AND r.item_id = f.experience_id AND r.last_used >= :cutoff))")

    def purge_old(self, owner_id: str, *, dry_run: bool = False,
                  now: float | None = None) -> dict:
        """يحذف إخفاقات المالك الأقدم من مدة الاحتفاظ، بأمان.

        * لا يحذف إلا من `execution_failures`؛ التجارب والمهارات لا تُمسّ.
        * لا يحذف أي سجل أحدث من مدة الاحتفاظ (حدّها الأدنى 7 أيام).
        * لا يحذف سجلاً محمياً (تجربة قيد المراجعة أو الاسترجاع).
        * يحذف على دفعة واحدة محدودة (`purge_batch`) في معاملة واحدة؛ إن بقي
          ما يصلح للحذف فاستدعاء آخر يكمل (`remaining`).
        * `dry_run=True` يعدّ فقط ولا يحذف.
        """
        owner_id = self.store._validate_owner_id(owner_id)
        lim = self.limits
        cutoff = (time.time() if now is None else float(now)) \
            - lim.retention_days * 86400
        args = {"owner": owner_id, "cutoff": cutoff,
                "batch": lim.purge_batch}
        conn = self.store._conn()
        try:
            with conn:
                old = conn.execute(
                    "SELECT COUNT(*) FROM execution_failures f WHERE "
                    "f.owner_id = :owner AND f.created < :cutoff",
                    args).fetchone()[0]
                eligible = conn.execute(
                    "SELECT COUNT(*) FROM execution_failures f WHERE "
                    "f.owner_id = :owner AND f.created < :cutoff AND NOT "
                    + self._PROTECTED, args).fetchone()[0]
                deleted = 0
                if not dry_run and eligible:
                    deleted = conn.execute(
                        "DELETE FROM execution_failures WHERE id IN ("
                        "SELECT f.id FROM execution_failures f WHERE "
                        "f.owner_id = :owner AND f.created < :cutoff AND NOT "
                        + self._PROTECTED +
                        " ORDER BY f.id LIMIT :batch)", args).rowcount
        finally:
            conn.close()
        return {"dry_run": bool(dry_run),
                "retention_days": lim.retention_days,
                "older_than_retention": old,
                "protected": old - eligible,
                "eligible": eligible,
                "deleted": deleted,
                "remaining": eligible - deleted if not dry_run else eligible}
