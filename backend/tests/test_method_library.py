"""اختبارات مكتبة الأساليب (C3) — بلا شبكة حقيقية.

الجالب يُختبر بدالة ``http_get`` مزيّفة تعيد استجابات بصيغة الواجهات الحقيقية،
والمزوّد بمزوّد مبرمج. لذلك هذه الاختبارات تثبت المنطق (التحقق، الرفض، الحساب)
ولا تثبت أن الشبكة الحقيقية تعمل: ذلك لم يُجرَّب من هذه البيئة.
"""

import asyncio
import json
import random

import pytest
from app.agent import method_library as ml

ARTICLE = ("K-means clustering is a method of vector quantization that "
           "partitions n observations into k clusters in which each "
           "observation belongs to the cluster with the nearest mean. " * 3)
ABSTRACT = ("We study the convergence of the k-means algorithm and show that "
            "Lloyd's iteration decreases the within-cluster sum of squares. " * 3)


def run(coro):
    return asyncio.run(coro)


# ------------------------------------------------------------ جالب مزيّف

def make_http(wiki=True, arxiv=True, crossref=True, offline=False):
    def http_get(url, timeout):
        if offline:
            raise ml.OfflineError("down")
        if "wikipedia.org" in url and "list=search" in url:
            if not wiki:
                return json.dumps({"query": {"search": []}})
            return json.dumps({"query": {"search": [
                {"title": "K-means clustering", "snippet": "<b>k-means</b> clustering"}]}})
        if "wikipedia.org" in url:
            return json.dumps({"query": {"pages": {"1": {"extract": ARTICLE}}}})
        if "arxiv.org" in url:
            if not arxiv:
                return "<feed xmlns='http://www.w3.org/2005/Atom'></feed>"
            return ("<feed xmlns='http://www.w3.org/2005/Atom'><entry>"
                    "<id>http://arxiv.org/abs/1234.5678</id>"
                    "<title>On k-means convergence</title>"
                    f"<summary>{ABSTRACT}</summary>"
                    "<published>2015-03-01T00:00:00Z</published></entry></feed>")
        if "crossref.org" in url:
            if not crossref:
                return json.dumps({"message": {"items": []}})
            return json.dumps({"message": {"items": [
                {"DOI": "10.1000/x1", "title": ["Least squares quantization (k-means)"],
                 "issued": {"date-parts": [[1982]]},
                 "container-title": ["IEEE Trans. Inf. Theory"],
                 "URL": "https://doi.org/10.1000/x1"},
                {"DOI": "10.1000/x2", "title": ["Unrelated paper on cooking"],
                 "issued": {"date-parts": [[2001]]}}]}})
        raise AssertionError(url)
    return http_get


class ScriptedProvider:
    """مزوّد يعيد ردوداً مبرمجة بالتتابع ويسجّل عدد الاستدعاءات."""

    def __init__(self, *replies):
        self.replies = list(replies)
        self.calls = []

    async def generate(self, messages, tools=None):
        self.calls.append(messages)
        reply = self.replies.pop(0) if len(self.replies) > 1 else self.replies[0]
        if not isinstance(reply, str):
            reply = json.dumps(reply, ensure_ascii=False)
        return {"text": reply, "tool_calls": [], "provider": "scripted"}


def good_pack(cites=("S1",)):
    return {"summary_ar": "ملخص", "sections": [
        {"key": "definition", "text": "Partitions data into k groups.", "cites": list(cites)},
        {"key": "steps", "items": ["Pick k centroids", "Assign points", "Update means"],
         "cites": list(cites)},
        {"key": "equations", "equations": [
            {"name": "objective", "expr": "J = Σ ||x − μ||²", "note": "SSE"}],
         "cites": list(cites),
         "diagrams": [{"type": "flow", "nodes": ["init", "assign", "update"]}]},
        {"key": "advantages", "items": ["Simple"], "cites": list(cites)},
    ]}


# ------------------------------------------------------------ الأسماء

def test_name_normalization_and_rejection():
    assert ml.normalize_method_name("  K-means \n") == "K-means"
    for bad in ("", "a", "   ", "---", "x" * 81):
        with pytest.raises(ml.MethodLibraryError) as e:
            ml.normalize_method_name(bad)
        assert e.value.code == "bad_name"


def test_mentions_name_variants():
    assert ml.mentions_name("K-means", "the kmeans algorithm")
    assert ml.mentions_name("K-means", "K means clustering")
    assert ml.mentions_name("CNN", "A CNN is a network")
    assert not ml.mentions_name("K-means", "random forests and boosting")


# ------------------------------------------------------------ المصادر

def test_fetcher_parses_real_response_shapes():
    f = ml.SourceFetcher(make_http())
    docs, errors = f.fetch_all("K-means")
    assert errors == {}
    assert {d.provider for d in docs} == {"wikipedia", "arxiv", "crossref"}
    wiki = next(d for d in docs if d.provider == "wikipedia")
    assert wiki.url.startswith("https://en.wikipedia.org/wiki/K-means")
    assert wiki.retrieved_at.endswith("Z")
    cr = [d for d in docs if d.provider == "crossref"]
    assert cr[0].doi == "10.1000/x1" and cr[0].venue.startswith("IEEE")


def test_all_offline_raises_offline_but_partial_failure_does_not():
    with pytest.raises(ml.OfflineError):
        ml.SourceFetcher(make_http(offline=True)).fetch_all("K-means")

    def flaky(url, timeout):
        if "arxiv" in url:
            raise ml.MethodLibraryError("source_http", "HTTP 500")
        return make_http()(url, timeout)
    docs, errors = ml.SourceFetcher(flaky).fetch_all("K-means")
    assert "arxiv" in errors and any(d.provider == "wikipedia" for d in docs)


def test_verification_filters_irrelevant_and_grades_level():
    docs, _ = ml.SourceFetcher(make_http()).fetch_all("K-means")
    text_docs, refs, rep = ml.verify_sources("K-means", docs)
    assert rep["level"] == "strong" and [d.id for d in text_docs] == ["S1", "S2"]
    assert len(refs) == 1 and refs[0].doi == "10.1000/x1"  # مرجع الطبخ مرفوض
    assert any(not s["verified"] for s in rep["sources"])

    off_topic = ml.SourceDoc("wikipedia", "Cooking", "u", "pasta " * 100, "t")
    t2, r2, rep2 = ml.verify_sources("K-means", [off_topic])
    assert t2 == [] and rep2["level"] == "none"
    short = ml.SourceDoc("wikipedia", "K-means", "u", "k-means", "t")
    assert ml.verify_sources("K-means", [short])[0] == []


# ------------------------------------------------------------ البحث والتعلم

def test_research_ready_with_two_independent_sources():
    p = ScriptedProvider(good_pack(("S1", "S2")))
    out = run(ml.research_method("K-means", fetcher=ml.SourceFetcher(make_http()), provider=p))
    assert out["status"] == "ready" and out["error"] is None
    assert len(out["sources"]) == 2 and out["references"][0]["doi"] == "10.1000/x1"
    keys = [s["key"] for s in out["pack"]["sections"]]
    assert "definition" in keys and "steps" in keys
    assert out["pack"]["sections"][2]["diagrams"][0]["type"] == "flow"


def test_research_single_source_is_learned_not_ready():
    p = ScriptedProvider(good_pack())
    f = ml.SourceFetcher(make_http(arxiv=False))
    out = run(ml.research_method("K-means", fetcher=f, provider=p))
    assert out["status"] == "learned"


def test_research_without_sources_fails_and_never_calls_the_model():
    p = ScriptedProvider(good_pack())
    f = ml.SourceFetcher(make_http(wiki=False, arxiv=False, crossref=False))
    out = run(ml.research_method("K-means", fetcher=f, provider=p))
    assert out["status"] == "failed" and out["error"] == "no_sources"
    assert out["pack"] is None and p.calls == []


def test_research_offline_raises_offline():
    f = ml.SourceFetcher(make_http(offline=True))
    with pytest.raises(ml.OfflineError):
        run(ml.research_method("K-means", fetcher=f, provider=ScriptedProvider("{}")))


def test_pack_accepts_two_valid_mandatory_sections():
    minimal = {"summary_ar": "ملخص", "sections": [
        {"key": "definition", "text": "K-means partitions observations into clusters.",
         "cites": ["S1"]},
        {"key": "steps", "items": ["Assign points to nearest centroid", "Update centroid means"],
         "cites": ["S1"]},
    ]}
    out = ml.validate_pack(minimal, {"S1"}, {"S1": ARTICLE})
    assert {s["key"] for s in out["sections"]} == {"definition", "steps"}


def test_sections_with_invented_citations_are_dropped_and_can_fail():
    pack = good_pack(("S1",))
    pack["sections"].append({"key": "history", "text": "made up", "cites": ["S9"]})
    out = run(ml.research_method("K-means", fetcher=ml.SourceFetcher(make_http()),
                                 provider=ScriptedProvider(pack)))
    assert "history" not in [s["key"] for s in out["pack"]["sections"]]
    assert "history" in out["pack"]["dropped"]

    all_bad = good_pack(("S7",))
    out2 = run(ml.research_method("K-means", fetcher=ml.SourceFetcher(make_http()),
                                  provider=ScriptedProvider(all_bad)))
    assert out2["status"] == "failed" and out2["error"] == "unverifiable"


def test_non_json_model_output_is_an_error_not_fake_knowledge():
    from app.models.model_provider import MockModelProvider
    with pytest.raises(ml.MethodLibraryError) as e:
        run(ml.research_method("K-means", fetcher=ml.SourceFetcher(make_http()),
                               provider=MockModelProvider()))
    assert e.value.code == "bad_model_output"


def test_json_extraction_handles_fences_and_prose():
    assert ml.parse_json_object('x ```json\n{"a": {"b": "}"}}\n``` y') == {"a": {"b": "}"}}
    with pytest.raises(ml.MethodLibraryError):
        ml.parse_json_object("no json here")


# ------------------------------------------------------------ الرسومات

def test_diagram_validation():
    assert ml.validate_diagram({"type": "flow", "nodes": ["a", "b"]})["nodes"] == ["a", "b"]
    assert ml.validate_diagram({"type": "flow", "nodes": ["a"]}) is None
    assert ml.validate_diagram({"type": "scatter", "series": [
        {"name": "c1", "points": [[1, 2], [3, 4]]}]})["series"][0]["points"][1] == [3.0, 4.0]
    assert ml.validate_diagram({"type": "scatter", "series": [
        {"points": [["x", 1]]}]}) is None
    assert ml.validate_diagram({"type": "bars", "labels": ["a"], "values": [1, 2]}) is None
    assert ml.validate_diagram({"type": "script", "code": "evil()"}) is None


# ------------------------------------------------------------ شرح

def explain_reply(body):
    return {"sections": [{"key": "definition_history", "title": "T", "body": body,
                          "examples": ["e1"], "grounded": True}]}


AR_TEXT = "خوارزمية التجميع تقسم البيانات إلى مجموعات حسب أقرب مركز لكل نقطة وتكرر العملية حتى الاستقرار"
FR_TEXT = "Cet algorithme répartit les données en groupes selon le centre le plus proche et il est utilisé pour la segmentation des clients dans les entreprises"
EN_TEXT = "The algorithm splits the data into groups by the nearest centre and it is used for the segmentation of customers in the companies"


def test_language_heuristic():
    assert ml.looks_like_language(AR_TEXT, "ar") and not ml.looks_like_language(AR_TEXT, "en")
    assert ml.looks_like_language(FR_TEXT, "fr") and not ml.looks_like_language(FR_TEXT, "ar")
    assert ml.looks_like_language(EN_TEXT, "en")


def full_explain_reply(body):
    return {"sections": [{"key": k, "title": "T", "body": body, "grounded": True}
                         for k in ml.EXPLAIN_KEYS]}


def test_explain_retries_when_language_is_wrong():
    pack = good_pack()
    p = ScriptedProvider(full_explain_reply(EN_TEXT), full_explain_reply(AR_TEXT))
    out = run(ml.explain_method("K-means", "ar", pack, provider=p))
    assert len(p.calls) == 2 and out["sections"][0]["body"] == AR_TEXT
    assert out["complete"] is True and out["missing"] == []
    assert "Arabic" in p.calls[0][1]["content"]
    assert out["lang"] == "ar" and out["sections"][0]["grounded"] is True


def test_explain_fails_if_language_never_matches_and_requires_pack():
    p = ScriptedProvider(explain_reply(EN_TEXT))
    with pytest.raises(ml.MethodLibraryError):
        run(ml.explain_method("K-means", "ar", good_pack(), provider=p))
    with pytest.raises(ml.MethodLibraryError) as e:
        run(ml.explain_method("K-means", "fr", {}, provider=p))
    assert e.value.code == "no_pack"
    with pytest.raises(ml.MethodLibraryError) as e:
        run(ml.explain_method("K-means", "de", good_pack(), provider=p))
    assert e.value.code == "bad_lang"


def test_deep_dive_prompt_contains_focus_and_language():
    p = ScriptedProvider(explain_reply(FR_TEXT))
    out = run(ml.explain_method("K-means", "fr", good_pack(), provider=p,
                                focus="Initialisation k-means++"))
    user = p.calls[0][1]["content"]
    assert "k-means++" in user and "French" in user and out["focus"].startswith("Init")


# ------------------------------------------------------------ امتحان

def make_exam_reply(level=5, n=7, prefix="Question", fresh=False):
    types = list(ml.QUESTION_TYPES)
    # fresh=True: مفردات مختلفة تماماً (لاختبار كاشف التكرار)
    template = ("{p} item {i}: zeta{i} eta{i} theta{i} iota{i} kappa{i} lambda{i} omicron{i}"
                if fresh else
                "{p} number {i} about distinct aspect alpha{i} beta{i} gamma{i} delta{i}")
    return {"title": "Exam", "questions": [
        {"type": types[i % len(types)], "topic": f"topic{i}",
         "prompt": template.format(p=prefix, i=i),
         "points": 10 + i, "model_answer": f"Full worked solution {i}",
         "rubric": ["r1"]} for i in range(n)]}


def test_exam_levels_validation_and_points_sum_100():
    for level in range(1, 7):
        spec = ml.LEVEL_SPEC[level]
        p = ScriptedProvider(make_exam_reply(level, n=max(7, spec["min_q"])))
        # الإنجليزية: نصوص الاختبار قصيرة فلا يُحكم على اللغة
        out = run(ml.generate_exam("K-means", "en", level, good_pack(), provider=p,
                                   rng=random.Random(1)))
        assert round(sum(q["points"] for q in out["questions"]), 1) == 100.0
        assert out["level"] == level and out["level_key"] == ml.LEVELS[level]
        assert "official" in out["disclaimer"]
        assert [q["id"] for q in out["questions"]][0] == "q1"


def test_exam_rejects_missing_types_and_too_few():
    few = make_exam_reply(n=3)
    with pytest.raises(ml.MethodLibraryError) as e:
        run(ml.generate_exam("K-means", "en", 6, good_pack(), provider=ScriptedProvider(few)))
    assert e.value.code == "exam_invalid"
    only_theory = {"questions": [{"type": "theory", "prompt": f"q {i} xx{i}",
                                  "points": 5, "model_answer": "a"} for i in range(8)]}
    with pytest.raises(ml.MethodLibraryError):
        run(ml.generate_exam("K-means", "en", 5, good_pack(),
                             provider=ScriptedProvider(only_theory)))


def test_exam_avoids_previous_questions():
    first = make_exam_reply(n=8, prefix="Original")
    avoid = [q["prompt"] for q in first["questions"][:5]]
    p = ScriptedProvider(first, make_exam_reply(n=8, prefix="Fresh", fresh=True))
    out = run(ml.generate_exam("K-means", "en", 5, good_pack(), provider=p, avoid=avoid))
    assert all(q["prompt"] not in avoid for q in out["questions"])
    assert len(p.calls) == 2  # الأولى سقطت لأن معظمها مكرر
    assert "DO NOT repeat" in p.calls[0][1]["content"]


def test_exam_angles_vary_with_rng_and_prompt_has_no_official_claim():
    seen = set()
    for seed in range(6):
        p = ScriptedProvider(make_exam_reply())
        run(ml.generate_exam("K-means", "en", 5, good_pack(), provider=p,
                             rng=random.Random(seed)))
        seen.add(p.calls[0][1]["content"].split("angles")[1][:60])
    assert len(seen) > 1
    assert "NEVER claim" in p.calls[0][0]["content"]


def test_exam_bad_arguments():
    p = ScriptedProvider(make_exam_reply())
    with pytest.raises(ml.MethodLibraryError) as e:
        run(ml.generate_exam("K-means", "en", 9, good_pack(), provider=p))
    assert e.value.code == "bad_level"
    with pytest.raises(ml.MethodLibraryError) as e:
        run(ml.generate_exam("K-means", "en", 3, {}, provider=p))
    assert e.value.code == "no_pack"


# ------------------------------------------------------------ تصحيح

def sample_exam():
    p = ScriptedProvider(make_exam_reply(5, n=7))
    return run(ml.generate_exam("K-means", "en", 5, good_pack(), provider=p,
                                rng=random.Random(0)))


def test_grading_clamps_scores_and_recomputes_total():
    exam = sample_exam()
    ids = [q["id"] for q in exam["questions"]]
    reply = {"summary": "ok", "total": 9999, "grades": [
        {"id": ids[0], "score": 9999, "reasoning": 9, "errors": ["e"], "feedback": "f"},
        {"id": ids[1], "score": -5, "reasoning": 2},
        {"id": ids[2], "score": "bad"}]}
    answers = {ids[0]: "ans", ids[1]: "ans", ids[2]: "ans"}
    out = ml.validate_grading(reply, exam, answers)
    first = out["grades"][0]
    assert first["score"] == first["max"] and first["reasoning"] == 5
    assert out["grades"][1]["score"] == 0 and out["grades"][2]["score"] == 0
    assert out["total"] == first["max"] and out["max"] == 100.0
    assert out["percent"] == first["max"]
    assert out["outcome"] == ml.outcome_for_percent(out["percent"])
    # الأسئلة غير المجاب عنها أصفار وتظهر في نقاط الضعف
    assert out["grades"][3]["skipped"] and exam["questions"][3]["topic"] in out["weaknesses"]


def test_grading_all_unanswered_makes_no_model_call():
    exam = sample_exam()
    p = ScriptedProvider("{}")
    out = run(ml.grade_exam(exam, {}, "en", provider=p))
    assert p.calls == [] and out["total"] == 0 and out["outcome"] == "failure"


def test_grading_calls_model_only_with_answered_questions():
    exam = sample_exam()
    qid = exam["questions"][0]["id"]
    p = ScriptedProvider({"summary": "s", "grades": [
        {"id": qid, "score": 5, "reasoning": 3, "errors": ["wrong step"], "feedback": "fb"}]})
    out = run(ml.grade_exam(exam, {qid: "my answer"}, "fr", provider=p))
    sent = p.calls[0][1]["content"]
    assert "my answer" in sent and exam["questions"][1]["prompt"] not in sent
    assert "French" in sent and out["grades"][0]["errors"] == ["wrong step"]
    assert out["grades"][0]["model_answer"]


def test_outcome_thresholds():
    assert ml.outcome_for_percent(70) == "success"
    assert ml.outcome_for_percent(69.9) == "partial"
    assert ml.outcome_for_percent(40) == "partial"
    assert ml.outcome_for_percent(39.9) == "failure"
