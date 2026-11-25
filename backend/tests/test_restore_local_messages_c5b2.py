"""C5B2 — نقطة `POST /restore` تضيف الرسائل المحلية الجديدة لمحادثة موجودة.

الحالة: مكتوب ولم يُشغَّل في بيئة الإعداد (لا fastapi ولا pytest). المنطق نفسه
مُشغَّل فعلاً على `MemoryStore` في `tools/check_restore_local_messages_c5b2.py`.
"""
from fastapi.testclient import TestClient

import main

client = TestClient(main.app)


def _mid(i):
    return "msg-" + f"{i:032x}"


def _m(role, text, i=None):
    m = {"role": role, "content": text}
    if i is not None:
        m["local_id"] = _mid(i)
    return m


def _restore(cid, msgs, owner=None):
    headers = {"X-Owner-ID": owner} if owner else {}
    return client.post(
        "/restore",
        json={"conversations": [{"id": cid, "messages": msgs}]},
        headers=headers,
    )


def _messages(cid):
    return client.get(f"/conversations/{cid}").json()["messages"]


def _server_conversation(monkeypatch):
    monkeypatch.setenv("IDRICI_PROVIDER", "mock")
    conv = client.post("/conversations", json={}).json()
    client.post("/chat", json={"message": "سؤال قديم", "conversation_id": conv["id"]})
    return conv["id"]


def test_new_local_messages_are_appended_to_existing_conversation(monkeypatch):
    cid = _server_conversation(monkeypatch)
    old = _messages(cid)

    out = _restore(cid, [_m("user", "من الهاتف 1", 1), _m("user", "من الهاتف 2", 2)]).json()

    after = _messages(cid)
    assert out["messages_appended"] == 2
    assert after[: len(old)] == old
    assert [m["content"] for m in after[len(old):]] == ["من الهاتف 1", "من الهاتف 2"]
    assert client.get(f"/conversations/{cid}").json()["conversation"]["id"] == cid


def test_resend_does_not_duplicate(monkeypatch):
    cid = _server_conversation(monkeypatch)
    batch = [_m("user", "مرة واحدة", 1)]
    assert _restore(cid, batch).json()["messages_appended"] == 1
    count = len(_messages(cid))

    again = _restore(cid, batch).json()

    assert again["messages_duplicate"] == 1
    assert "messages_appended" not in again
    assert len(_messages(cid)) == count


def test_sync_never_replaces_old_server_messages(monkeypatch):
    cid = _server_conversation(monkeypatch)
    old = _messages(cid)

    out = _restore(cid, [_m("user", "نص آخر"), _m("assistant", "رد آخر")]).json()

    assert out["messages_ignored_existing"] == 2
    assert _messages(cid) == old


def test_other_owner_conversation_is_untouched(monkeypatch):
    cid = _server_conversation(monkeypatch)
    old = _messages(cid)

    out = _restore(cid, [_m("user", "اختراق", 9)], owner="intruder").json()

    assert out["conversations"] == 0 and "messages_appended" not in out
    assert _messages(cid) == old


def test_restore_still_requires_api_key(monkeypatch):
    monkeypatch.setenv("IDRICI_API_KEY", "s3cret")
    assert _restore("abc", [_m("user", "x", 1)]).status_code == 401
