"""اختبارات نقاط نهاية مكتبة الأساليب (C3) عبر TestClient.

تستورد هذه الاختبارات مساعدات اختبار المنطق من ``test_method_library``؛ الجالب
والمزوّد مزيّفان فلا شبكة حقيقية ولا نموذج حقيقي.
"""

import pytest  # noqa: F401
from fastapi.testclient import TestClient

import main
from app.agent import method_library as ml
from test_method_library import (
    AR_TEXT, ScriptedProvider, explain_reply, good_pack, make_exam_reply,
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
    use(monkeypatch, ScriptedProvider(explain_reply(AR_TEXT)))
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
