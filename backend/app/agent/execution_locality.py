"""تصنيف قدرة التنفيذ المحلي: هل تُنفَّذ المهمة دون إنترنت؟ (B111).

مصنِّف قراءة فقط **فوق** ما هو موجود، لا تنفيذ فيه ولا جداول جديدة ولا نظام
تأجيل. يجيب عن سؤال واحد قبل أن يقرر التوجيه: هل تكفي الأدوات والمهارات
والبيانات المتاحة **الآن** لتنفيذ هذه المهمة محلياً؟

الأصناف الثلاثة (لكل مهمة فرعية ثم للمهمة كلها):

* `local`: كل ما تحتاجه موجود فعلاً ويعمل بلا شبكة: مهارة أو إجراء كل أدواته
  محلية (`LOCAL_TOOLS`) ومدخلاته مكتملة، أو جواب من المعرفة المحلية المسجَّلة
  لسؤال لا ينفَّذ فيه شيء.
* `api`: تحتاج أداة شبكية (GitHub وRender وما ليس محلياً) أو **نموذجاً لغوياً**
  من مزود API مسجَّل، أو لا يوجد لها مصدر محلي موثوق.
* `mixed`: بعضها يُنفَّذ محلياً وبعضها يحتاج API (مهمتان فرعيتان مختلفتان، أو
  مهارة واحدة تجمع أدوات محلية وشبكية، أو طلب يذكر الإنترنت صراحةً بجانب جزء
  محلي).

**قاعدة الصدق:** لا يُصنَّف شيء `local` إلا بعد التحقق من وجوده الآن:

1. الأداة مسجَّلة ومتصلة (`check_plan` مقابل السجل الحالي، كما يفعل المخطِّط)؛
2. المهارة أو الإجراء موجود وخطته صالحة ومدخلاته مكتملة (`bindings`)؛
3. المعرفة المحلية فيها عنصر مناسب غير متنازَع عليه (لأسئلة المعرفة فقط).

**لا نموذج محلي مُدَّعى:** ما لا تغطيه مهارة ولا إجراء ولا معرفة يحتاج نموذجاً
لغوياً. لا يُعدّ هذا محلياً إلا إذا كان في سجل المزودين محوّل `local_only`
**حقيقي** مفعَّل ومضبوط (المزود التجريبي `mock` للاختبار وليس نموذجاً). حالياً لا
يوجد في الشيفرة محوّل كهذا، فالنتيجة الافتراضية «لا نموذج محلي مثبت» ويُصنَّف
هذا الجزء `api`. أي مزود API مسجَّل (أياً كان نوعه) يبقى مدعوماً: التصنيف لا
يسمّي مزوداً ولا يحصر القائمة؛ اختيار المزود من اختصاص `ProviderRouter`.

**الحدود:** لا يُنفَّذ شيء ولا يُرسَل أي طلب شبكة ولا يُكتب شيء. حالة الاتصال
تُمرَّر من المستدعي (آخر حالة محفوظة) ولا تُفحص هنا. مبدأ «لا حاجة للمزود»
لا يعني أن الموافقات تسقط: خطوات التنفيذ تبقى بموافقة المستخدم عبر المخطِّط.
"""
from __future__ import annotations

from typing import Any

from app.agent.decision_brain import (
    _ACTION, _INQUIRY, _INTERNET, _SENSITIVE, LOCAL_TOOLS,
)
from app.agent.skill_runner import SkillPlanError, check_plan

CLASS_LOCAL = "local"
CLASS_API = "api"
CLASS_MIXED = "mixed"
CLASSES = (CLASS_LOCAL, CLASS_API, CLASS_MIXED)

SRC_SKILL = "skill"
SRC_PROCEDURE = "procedure"
SRC_KNOWLEDGE = "knowledge"
SRC_MODEL = "language_model"

MAX_BLOCKERS = 6


def _check(name: str, ok: bool, detail: str) -> dict[str, Any]:
    return {"name": name, "ok": bool(ok), "detail": detail}


def local_model_status(router: Any = None) -> dict[str, Any]:
    """هل يوجد نموذج محلي **مثبت فعلاً**؟ من سجل المزودين فقط، بلا افتراض.

    يُعدّ نموذجاً محلياً محوّلٌ `local_only` غير التجريبي، مفعَّلٌ ومضبوط.
    بلا موجّه أو عند أي خطأ في القراءة: غير مثبت (لا يُدَّعى ما لا يُرى).
    """
    base = {"installed": False, "providers": [],
            "note": "لا نموذج محلي مثبت؛ المهام اللغوية تحتاج مزود API."}
    if router is None:
        return {**base, "basis": "no_router"}
    try:
        found = []
        for cfg, adapter in router.registry.adapters():
            if adapter is None or not getattr(adapter, "local_only", False):
                continue
            if adapter.kind == "mock" or not cfg.enabled:
                continue  # التجريبي للاختبار وليس نموذجاً حقيقياً
            if adapter.is_configured():
                found.append(cfg.name)
    except Exception:  # noqa: BLE001 - القراءة معلومة فقط
        return {**base, "basis": "unreadable"}
    if not found:
        return {**base, "basis": "registry"}
    return {"installed": True, "providers": sorted(found),
            "basis": "registry",
            "note": "نموذج محلي مسجَّل ومضبوط؛ لم يُجرَّب هنا."}


class LocalityClassifier:
    """يصنّف المهمة: محلية أم تحتاج API أم مختلطة، بعد التحقق من المتاح."""

    def __init__(self, store, runner, planner=None, knowledge=None) -> None:
        from app.agent.composite_planner import CompositePlanner
        from app.agent.task_knowledge import TaskKnowledge

        self.store = store
        self.registry = runner.registry
        self.planner = planner or CompositePlanner(store, runner)
        self.knowledge = knowledge or TaskKnowledge(
            store, self.registry, self.planner.library)

    # ------------------------------------------------------------ مصادر محلية
    def _plan_source(self, owner_id: str, sub: dict, goal: str,
                     checks: list, blockers: list) -> dict | None:
        """أفضل مهارة/إجراء قابل للتنفيذ الآن (أدواته مسجَّلة ومدخلاته كاملة)."""
        try:
            cands = self.planner._candidates(owner_id, sub, goal)
        except (ValueError, KeyError) as exc:
            blockers.append(f"تعذّر قراءة المهارات والإجراءات: {str(exc)[:120]}")
            return None
        ready = []
        for kind, sid, score, steps, missing, ver in cands:
            label = f"{kind} #{sid}"
            if steps is None:
                blockers.append(f"{label}: ينقص مدخل ({', '.join(missing)})")
                continue
            if not steps:
                continue
            try:
                check_plan(steps, self.registry)
            except SkillPlanError as exc:
                blockers.append(f"{label}: {exc.problems[0][:140]}")
                continue
            ready.append((score, kind == SRC_SKILL, sid, kind, steps, ver))
        if not ready:
            return None
        ready.sort(key=lambda r: r[:3], reverse=True)
        score, _, sid, kind, steps, ver = ready[0]
        names: list[str] = []
        for s in steps:
            tool = s.get("tool") if isinstance(s, dict) else None
            if isinstance(tool, str) and tool not in names:
                names.append(tool)
        checks.append(_check("tools_registered", True,
                             "كل أدوات الخطة مسجَّلة ومتصلة الآن: "
                             + ", ".join(names)))
        checks.append(_check("inputs_present", True,
                             "مدخلات الخطة مكتملة وصالحة"))
        return {"kind": kind, "id": sid, "version": ver,
                "score": round(float(score), 3), "tools": names}

    def _rejected_skills(self, owner_id: str, text: str,
                         blockers: list) -> None:
        """مهارات مطابقة رفضها المحدِّد (أداة ناقصة، موثوقية) لتفسير الرفض."""
        try:
            sel = self.planner.selector.select(owner_id, text, limit=0)
        except ValueError:
            return
        for r in sel.get("rejected", [])[:3]:
            blockers.append(f"skill «{r['name']}»: {r['reason'][:140]}")

    def _knowledge_source(self, owner_id: str, text: str,
                          checks: list) -> dict | None:
        try:
            found = self.knowledge.retrieve(owner_id, text, limit=3,
                                            with_procedures=False)
        except ValueError:
            return None
        usable = [k for k in found.get("knowledge", [])
                  if not k.get("disputed")]
        if not usable:
            return None
        checks.append(_check("knowledge_present", True,
                             f"{len(usable)} عنصر معرفة محلي غير متنازَع عليه"))
        return {"kind": SRC_KNOWLEDGE, "id": None, "version": None,
                "items": [k["id"] for k in usable]}

    # ------------------------------------------------------------ مهمة فرعية
    def _unit(self, owner_id: str, sub: dict, goal: str, bindings: dict,
              model: dict) -> dict:
        text = sub["goal"]
        net_terms = sorted({m.group(0).lower()
                            for m in _INTERNET.finditer(text)})
        sensitive = bool(_SENSITIVE.search(text))
        inquiry = (bool(_INQUIRY.search(text)) and not _ACTION.search(text)
                   and not sensitive)
        probe = {"goal": text, "pin": sub.get("pin") or {},
                 "bindings": {**bindings, **(sub.get("bindings") or {})}}
        checks: list[dict] = []
        blockers: list[str] = []

        source = self._plan_source(owner_id, probe, goal, checks, blockers)
        if source is None:
            self._rejected_skills(owner_id, text, blockers)
            if inquiry:
                source = self._knowledge_source(owner_id, text, checks)

        local_tools = [t for t in (source or {}).get("tools", [])
                       if t in LOCAL_TOOLS]
        net_tools = [t for t in (source or {}).get("tools", [])
                     if t not in LOCAL_TOOLS]
        needs_model = source is None
        if source is not None:
            cls = (CLASS_LOCAL if not net_tools else
                   CLASS_API if not local_tools else CLASS_MIXED)
        else:
            checks.append(_check(
                "local_source", False,
                "لا مهارة ولا إجراء ولا معرفة محلية مناسبة متاحة الآن"))
            checks.append(_check("local_model", model["installed"],
                                 model["note"]))
            cls = CLASS_LOCAL if model["installed"] else CLASS_API
            source = {"kind": SRC_MODEL, "id": None, "version": None,
                      "local": bool(model["installed"])}
        if net_terms and cls == CLASS_LOCAL:
            # الطلب يذكر الإنترنت صراحةً ولا مصدر محلي يغطي ذلك الجزء.
            cls = CLASS_MIXED
            blockers.append("الطلب يشير إلى الإنترنت أو خدمة خارجية؛ "
                            "هذا الجزء لا يُنفَّذ محلياً")
        needs_provider = needs_model and not model["installed"]
        return {
            "index": sub.get("index"), "goal": text, "class": cls,
            "source": source, "needs_language_model": needs_model,
            "needs_provider": needs_provider,
            "explicit_network": bool(net_terms), "internet_terms": net_terms,
            "tools": {"local": local_tools, "network": net_tools},
            "checks": checks, "blockers": blockers[:MAX_BLOCKERS]}

    # ------------------------------------------------------------ التصنيف
    def classify(self, owner_id: str, task: str,
                 bindings: dict | None = None, subtasks: list | None = None,
                 *, router: Any = None, online: bool | None = None) -> dict:
        """يصنّف المهمة ويعيد نتيجة تقرؤها طبقة التوجيه. لا شيء يُنفَّذ."""
        owner_id = self.store._validate_owner_id(owner_id)
        if bindings is not None and not isinstance(bindings, dict):
            raise ValueError("bindings must be an object")
        info = self.planner.analyze(owner_id, task, subtasks)
        model = local_model_status(router)
        units = [self._unit(owner_id, s, info["goal"], bindings or {}, model)
                 for s in info["subtasks"]]
        classes = {u["class"] for u in units}
        route = (CLASS_LOCAL if classes == {CLASS_LOCAL} else
                 CLASS_API if classes == {CLASS_API} else CLASS_MIXED)
        needs_provider = any(u["needs_provider"] for u in units)
        needs_network_tools = any(u["tools"]["network"]
                                  or u["explicit_network"] for u in units)
        readiness = self._readiness(route, needs_provider, router, online)
        return {
            "task": info["goal"], "route": route, "executed": False,
            "units": units,
            "local_units": [u["index"] for u in units
                            if u["class"] == CLASS_LOCAL],
            "api_units": [u["index"] for u in units
                          if u["class"] == CLASS_API],
            "mixed_units": [u["index"] for u in units
                            if u["class"] == CLASS_MIXED],
            "needs_provider": needs_provider,
            "needs_network_tools": needs_network_tools,
            "local_model": model, "readiness": readiness,
            "summary": self._summary(route, units, model)}

    @staticmethod
    def _readiness(route: str, needs_provider: bool, router: Any,
                   online: bool | None) -> dict:
        """جاهزية الجزء الشبكي الآن (قراءة فقط): None = غير معروف."""
        provider = None
        if needs_provider and router is not None:
            try:
                provider = router.preview().get("selected")
            except Exception:  # noqa: BLE001 - معلومة فقط
                provider = None
        if route == CLASS_LOCAL:
            api_ready = None  # لا جزء شبكياً
        elif online is False:
            api_ready = False
        elif needs_provider and router is not None and provider is None:
            api_ready = False
        elif online is None or (needs_provider and router is None):
            api_ready = None
        else:
            api_ready = True
        return {"online": online, "provider_selected": provider,
                "local_part_ready": route != CLASS_API,
                "api_part_ready": api_ready}

    @staticmethod
    def _summary(route: str, units: list, model: dict) -> str:
        n = len(units)
        text = {CLASS_LOCAL: "المهمة قابلة للتنفيذ محلياً دون إنترنت بعد "
                             "التحقق من الأدوات والمهارات والبيانات.",
                CLASS_API: "المهمة تحتاج API (أداة شبكية أو نموذج لغوي من "
                           "مزود) ولا يمكن تصنيفها محلية.",
                CLASS_MIXED: "المهمة مختلطة: جزء يُنفَّذ محلياً وجزء يحتاج "
                             "API."}[route]
        if n > 1:
            by = {c: sum(u["class"] == c for u in units) for c in CLASSES}
            text += (f" ({by[CLASS_LOCAL]} محلية، {by[CLASS_API]} API، "
                     f"{by[CLASS_MIXED]} مختلطة من {n})")
        if not model["installed"] and any(u["needs_language_model"]
                                          for u in units):
            text += " لا نموذج محلي مثبت."
        return text
