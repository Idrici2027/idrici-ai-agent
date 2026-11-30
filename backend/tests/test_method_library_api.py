"""اختبارات نقاط نهاية مكتبة الأساليب (C3) عبر TestClient.

تستورد هذه الاختبارات مساعدات اختبار المنطق من ``test_method_library``؛ الجالب
والمزوّد مزيّفان فلا شبكة حقيقية ولا نموذج حقيقي.
"""

import pytest  # noqa: F401
from fastapi.testclient import TestClient

import main
from app.agent import method_library as ml
from test_method_library import (
    AR_TEXT, ScriptedProvider, full_explain_reply, good_pack, make_exam_reply,
    make_http,
)

client = TestClient(main.app)


def use(monkeypatch, provider, http=None):
    monkeypatch.setattr(main, "get_provider",
                        lambda requirements=None, *, name=None: provider)
    monkeypatch.setattr(main, "get_source_fetcher",
                        lambda: ml.SourceFetcher(http or make_http()))


def test_research_endpoint_success_failure_and_offline(monkeypatch):
    use(monkeypatch, ScriptedProvider(good_pack(("S1", "S2"))))
    r = client.post("/methods/research", json={"name": "K-means"})
    assert r.status_code == 200 and r.json()["status"] == "ready"

    use(monkeypatch, ScriptedProvider("{}"), make_http(wiki=False, arxiv=False, crossref=False))
    r = client.post("/methods/research", json={"name": "K-means"})
    assert r.status_code == 200 and r.json()["status"] == "failed"

    use(monkeypatch, ScriptedProvider("{}"), make_http(offline=True))
    r = client.post("/methods/research", json={"name": "K-means"})
    assert r.status_code == 503 and r.json()["detail"]["code"] == "offline"

    r = client.post("/methods/research", json={"name": "---"})
    assert r.status_code == 400 and r.json()["detail"]["code"] == "bad_name"


def test_explain_exam_grade_endpoints(monkeypatch):
    use(monkeypatch, ScriptedProvider(full_explain_reply(AR_TEXT)))
    r = client.post("/methods/explain", json={
        "name": "K-means", "lang": "ar", "pack": good_pack()})
    assert r.status_code == 200 and r.json()["lang"] == "ar"
    assert client.post("/methods/explain", json={
        "name": "K-means", "lang": "de", "pack": good_pack()}).status_code == 422

    use(monkeypatch, ScriptedProvider(make_exam_reply(5, 7)))
    r = client.post("/methods/exam", json={
        "name": "K-means", "lang": "en", "level": 5, "pack": good_pack()})
    assert r.status_code == 200
    exam = r.json()
    assert client.post("/methods/exam", json={
        "name": "K-means", "lang": "en", "level": 7, "pack": good_pack()}).status_code == 422

    qid = exam["questions"][0]["id"]
    use(monkeypatch, ScriptedProvider({"grades": [{"id": qid, "score": 3}]}))
    r = client.post("/methods/grade", json={
        "exam": exam, "answers": {qid: "x"}, "lang": "en"})
    assert r.status_code == 200 and r.json()["max"] == 100.0


def test_provider_exception_becomes_502_code(monkeypatch):
    class Boom:
        async def generate(self, messages, tools=None):
            raise RuntimeError("quota")
    use(monkeypatch, Boom())
    r = client.post("/methods/research", json={"name": "K-means"})
    assert r.status_code == 502 and r.json()["detail"]["code"] == "provider_failed"


def test_method_endpoints_require_api_key(monkeypatch):
    monkeypatch.setenv("IDRICI_API_KEY", "s3cret")
    for path in ("research", "explain", "exam", "grade"):
        assert client.post(f"/methods/{path}", json={}).status_code == 401


def test_research_endpoint_s01_clarification_cache_and_history(monkeypatch):
    """S01: التباس ⇒ مرشحون؛ سجل صالح ⇒ cached بلا بحث؛ سجل فشل ⇒ لا تكرار."""
    use(monkeypatch, ScriptedProvider("{}"))
    r = client.post("/methods/research", json={"name": "LDA"})
    body = r.json()
    assert r.status_code == 200 and body["status"] == "needs_clarification"
    assert {c["id"] for c in body["candidates"]} == {"lda_linear", "lda_latent"}

    use(monkeypatch, ScriptedProvider(good_pack(("S1", "S2"))))
    first = client.post("/methods/research", json={"name": "K-means"}).json()
    assert first["recognition"]["canonical_name"]

    provider = ScriptedProvider("{}")
    use(monkeypatch, provider, make_http(offline=True))
    again = client.post("/methods/research", json={
        "name": "kmeans", "known": first["recognition"], "have_pack": True}).json()
    assert again["status"] == "cached" and again["searches"] == 0 and provider.calls == []

    use(monkeypatch, ScriptedProvider("{}"), make_http(wiki=False, arxiv=False, crossref=False))
    failed = client.post("/methods/research", json={"name": "Zorblax smoothing"}).json()
    assert failed["status"] == "failed" and failed["failure"]["attempts"]
    again = client.post("/methods/research", json={
        "name": "Zorblax smoothing", "history": [failed["failure"]]}).json()
    assert again["error"] == "strategies_exhausted" and again["searches"] == 0


def test_discover_endpoint_returns_review_candidates(monkeypatch):
    """نقطة الاكتشاف: مرشحون للمراجعة فقط وتتطلب مفتاح API (لم تُشغَّل في بيئة التطوير)."""
    from test_source_registry import make_discovery_http
    monkeypatch.setattr(main, "get_source_fetcher",
                        lambda: ml.SourceFetcher(make_discovery_http()))
    monkeypatch.setattr("time.sleep", lambda s: None)   # لا انتظار آداب arXiv في الاختبار
    r = client.get("/methods/discover?tags=ml&days=365&limit=5")
    assert r.status_code == 200
    body = r.json()
    assert body["review_required"] is True and body["methods"]
    monkeypatch.setenv("IDRICI_API_KEY", "s3cret")
    assert client.get("/methods/discover").status_code in (401, 403)
