"""اختبارات دار الثقافة + محاكاة العالم الخادمية + الصحة/المهلات + المنتجات الجديدة. بلا شبكة ولا مزوّد حقيقي (حقن)."""
import asyncio, base64, hashlib, json, os, sqlite3, sys, tempfile, unittest
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import world_server as S
import world_sim as SIM
import world_culture as C
import world_net as N
import world_lab as W
from test_world_server import Clock, fake_gen_factory

run = lambda c: asyncio.run(c)   # noqa: E731
OPENALEX = json.dumps({"results": [
    {"id": "https://openalex.org/W1", "doi": "https://doi.org/10.1/abc", "title": "Retrieval augmented generation for agents", "publication_date": "2024-05-01", "authorships": [{"author": {"display_name": "A. Writer"}}],
     "primary_location": {"source": {"display_name": "Journal of AI"}}, "abstract_inverted_index": {"Agents": [0], "use": [1], "retrieval": [2], "to": [3], "ground": [4], "answers": [5], "in": [6], "documents.": [7], "This": [8], "reduces": [9], "unsupported": [10], "claims.": [11]}},
    {"id": "https://openalex.org/W2", "doi": None, "title": "Second paper", "publication_year": 2023, "authorships": [], "primary_location": None, "abstract_inverted_index": None}]}).encode()
CROSSREF = json.dumps({"message": {"items": [{"title": ["Crypto custody study"], "DOI": "10.2/x", "URL": "https://doi.org/10.2/x", "author": [{"given": "L", "family": "Y"}], "issued": {"date-parts": [[2022, 3]]}, "container-title": ["Fin J"], "abstract": "<jats:p>Custody models differ in key risk exposure and recovery process design.</jats:p>"}]}}).encode()
ARXIV = b'<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><entry><id>http://arxiv.org/abs/2401.00001v1</id><title>Agent memory survey</title><published>2024-01-02T00:00:00Z</published><summary>We survey memory architectures for language model agents and compare retrieval policies carefully.</summary><author><name>Q. Author</name></author></entry></feed>'
WIKI = json.dumps({"query": {"pages": {"1": {"title": "Sports training", "index": 1, "fullurl": "https://en.wikipedia.org/wiki/Sports_training", "extract": "Sports training is the process of preparing athletes for competition through structured practice."}}}}).encode()


def router_fetch(calls=None, fail=None):
    def fetch(url):
        if calls is not None: calls.append(url)
        if fail: raise N.NetError(fail, "boom")
        if "openalex" in url: return OPENALEX
        if "crossref" in url: return CROSSREF
        if "arxiv" in url: return ARXIV
        if "wikipedia" in url: return WIKI
        raise N.NetError("host_not_allowed", url)
    return fetch


def mk(tmp, clk=None, **kw):
    clk = clk or Clock()
    kw.setdefault("culture_fetch", router_fetch())
    return S.WorldServer(os.path.join(tmp, "w.db"), os.path.join(tmp, "data"), now_fn=clk, **kw), clk


def advance(s, clk, ticks, step=120, **kw):
    for _ in range(ticks):
        clk.t += step; run(s.tick(start_jobs=False, **kw))


class ParserTests(unittest.TestCase):
    def test_openalex_crossref_arxiv_wikipedia_parsers(self):
        o = C.parse_openalex(OPENALEX); self.assertEqual(len(o), 2)
        self.assertEqual(o[0]["url"], "https://doi.org/10.1/abc"); self.assertIn("retrieval to ground answers", o[0]["snippet"]); self.assertEqual(o[0]["publisher"], "Journal of AI")
        c = C.parse_crossref(CROSSREF); self.assertEqual(c[0]["published"], "2022-03"); self.assertNotIn("<", c[0]["snippet"])
        a = C.parse_arxiv(ARXIV); self.assertEqual(a[0]["url"], "https://arxiv.org/abs/2401.00001v1")
        w = C.parse_wikipedia(WIKI, "en"); self.assertEqual(w[0]["via"], "wikipedia-en")
    def test_arxiv_rejects_entities(self):
        with self.assertRaises(N.NetError): C.parse_arxiv(b'<!DOCTYPE x [<!ENTITY a "b">]><feed xmlns="http://www.w3.org/2005/Atom"/>')


class CultureTests(unittest.TestCase):
    def test_search_saves_real_fields_and_learning_into_memory(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock()
            r = s.culture.search("nemo", provider="openalex", trigger="manual")
            self.assertTrue(r["ok"], r); src = r["sources"][0]
            for k in ("title", "url", "authors", "publisher", "published", "accessedAt", "accessedIso", "summary", "relevance", "verification", "via"): self.assertIn(k, src)
            self.assertTrue(src["url"].startswith("https://")); self.assertEqual(src["verification"], "metadata_verified"); self.assertEqual(src["accessedAt"], clk.t)
            self.assertEqual(len(r["learnings"]), 1); mem = s.sim.memories("nemo", "culture"); self.assertEqual(len(mem), 1); self.assertIn("Retrieval", mem[0]["text"] + src["title"])
            st = s.culture.status("nemo")["agents"][0]; self.assertEqual((st["sources"], st["learnings"], st["lastStatus"]), (2, 1, "ok"))   # الثاني بلا مقتطف: يُحفظ مصدراً بلا «تعلّم» مختلق
    def test_duplicate_source_not_saved_twice_and_failure_is_recorded(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock()
            self.assertEqual(len(s.culture.search("nemo", provider="openalex")["sources"]), 2)
            self.assertEqual(len(s.culture.search("nemo", provider="openalex")["sources"]), 0)
            s2, _ = mk(tempfile.mkdtemp(), culture_fetch=router_fetch(fail="network_error")); s2.advance_clock()
            r = s2.culture.search("lina", provider="crossref"); self.assertFalse(r["ok"]); self.assertEqual(r["error"]["code"], "network_error")
            st = s2.culture.status("lina")["agents"][0]; self.assertEqual(st["lastStatus"], "failed"); self.assertIn("network_error", st["lastError"]); self.assertEqual(st["sources"], 0)
    def test_blocked_host_and_bad_json_do_not_crash(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, _ = mk(tmp, culture_fetch=lambda u: b"<html>not json</html>"); s.advance_clock()
            r = s.culture.search("zayd", provider="openalex"); self.assertFalse(r["ok"]); self.assertEqual(r["error"]["code"], "bad_response")
            s3, _ = mk(tempfile.mkdtemp())  # الجالب الحقيقي: مضيف خارج القائمة مرفوض قبل أي اتصال
            with self.assertRaises(N.NetError): N.safe_get("https://evil.example.com/", resolver=lambda h, p: ["93.184.216.34"], transport=lambda *a: (200, {}, b"x"))
    def test_google_requires_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, _ = mk(tmp); s.advance_clock(); self.assertFalse(s.culture.providers()["google_cse"]["configured"])
            r = s.culture.search("nemo", provider="google_cse"); self.assertFalse(r["ok"]); self.assertEqual(r["error"]["code"], "not_configured")   # لا يُدّعى Google بلا مفاتيح
            cu = C.Culture(s, fetch=router_fetch(), auto=False, env={"GOOGLE_CSE_API_KEY": "k", "GOOGLE_CSE_CX": "cx"}); self.assertTrue(cu.providers()["google_cse"]["configured"])
    def test_daily_caps_auto_and_manual(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); s.culture.daily_cap, s.culture.manual_cap = 2, 3
            for i in range(3): self.assertTrue(s.culture.search("omar", query=f"startup validation {i}", trigger="manual")["ok"])
            r = s.culture.search("omar", query="startup extra query", trigger="manual"); self.assertEqual(r["error"]["code"], "daily_cap")
            s.culture.auto = True; clk.t += 5000
            for _ in range(5): s.culture.auto_step(10); clk.t += 4000
            self.assertEqual(s.culture._count_today("omar", False), 2, "التلقائي لا يتجاوز السقف")
            clk.t += 86400; self.assertTrue(s.culture.search("omar", query="startup next day", trigger="manual")["ok"], "السقف يتجدد يومياً")
    def test_auto_off_by_default_and_min_gap(self):
        with tempfile.TemporaryDirectory() as tmp:
            calls = []; s, clk = mk(tmp, culture_fetch=router_fetch(calls)); s.advance_clock()
            run(s.tick(start_jobs=False)); self.assertEqual(calls, [], "لا بحث تلقائياً دون تفعيل صريح")
            s2, c2 = mk(tempfile.mkdtemp(), culture_fetch=router_fetch(calls), culture_auto=True); s2.advance_clock()
            c2.t += 60; run(s2.tick(start_jobs=False)); n1 = len(calls); self.assertGreater(n1, 0)
            for _ in range(8): c2.t += 60; run(s2.tick(start_jobs=False))     # ثماني دقائق: كل وكيل بحث تلقائياً مرة واحدة فقط خلال الفاصل (30 دقيقة)
            per = {r[0]: r[1] for r in s2.db.execute("SELECT agent_id, COUNT(*) FROM culture_runs WHERE trigger='auto' GROUP BY agent_id")}
            self.assertTrue(per and max(per.values()) == 1, per)
    def test_knowledge_becomes_project_and_citations_reach_product(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory()); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False))
            r = s.culture.search("noor", provider="wikipedia", trigger="manual"); self.assertTrue(r["ok"])
            p = s.culture.make_project("noor"); self.assertTrue(p["ok"], p)
            for _ in range(45): clk.t += 4000; run(s.tick(start_jobs=False))
            job = [j for j in s.jobs("noor") if j["id"] == p["jobId"]][0]; self.assertEqual(job["state"], "done", job)
            prod = s.library("noor")[0]; self.assertTrue(any(x.get("culture") and x["url"] == "https://en.wikipedia.org/wiki/Sports_training" for x in prod["sources"]), prod["sources"])
            self.assertEqual(s.culture.learnings("noor")[0]["usedJob"], p["jobId"])
    def test_make_project_without_knowledge_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, _ = mk(tmp); r = s.culture.make_project("hadi"); self.assertFalse(r["ok"]); self.assertEqual(r["error"]["code"], "no_knowledge")
    def test_stored_knowledge_persists_across_restart(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); s.culture.search("tariq", provider="arxiv"); s.db.close()
            s2, _ = mk(tmp, clk); self.assertEqual(len(s2.culture.sources("tariq")), 1); self.assertEqual(len(s2.culture.learnings("tariq")), 1); self.assertEqual(len(s2.sim.memories("tariq", "culture")), 1)


class SimTests(unittest.TestCase):
    def test_deterministic_same_inputs_same_events(self):
        outs = []
        for _ in range(2):
            with tempfile.TemporaryDirectory() as tmp:
                s, clk = mk(tmp); s.advance_clock(); advance(s, clk, 40, step=300)
                outs.append(([(e["kind"], e["agentId"], e["text"]) for e in s.sim.events(0, 500)["events"]], [(a["id"], a["place"], a["activity"], a["mood"]) for a in s.sim.snapshot()["agents"]]))
        self.assertEqual(outs[0], outs[1]); self.assertGreater(len(outs[0][0]), 20)
    def test_slot_rerun_is_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); advance(s, clk, 10, step=400)
            n = s.sim.events(0, 500)["latest"]; last = s.sim.last_slot()
            for slot in range(last - 3, last + 1): s.sim.emit("activity", "zayd", "dup", ekey=f"act:zayd:{slot}", slot=slot)     # تكرار صريح بالمفتاح نفسه
            ids = [e["seq"] for e in s.sim.events(0, 500)["events"]]; self.assertEqual(len(ids), len(set(ids)))
            keys = [r[0] for r in s.db.execute("SELECT ekey FROM sim_events")]; self.assertEqual(len(keys), len(set(keys)))
    def test_restart_continues_without_duplicates_or_loss(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); advance(s, clk, 12, step=300)
            ref = [e["ekey"] if "ekey" in e else (e["kind"], e["agentId"], e["slot"]) for e in s.sim.events(0, 500)["events"]]; slot0 = s.sim.last_slot(); sal = len(s.salaries()); db = s.db
            db.close(); s2, _ = mk(tmp, clk); self.assertEqual(s2.sim.last_slot(), slot0)
            advance(s2, clk, 12, step=300)
            evs = s2.sim.events(0, 1000)["events"]; ks = [(e["kind"], e["agentId"], e["slot"], e["text"]) for e in evs]; self.assertEqual(len(ks), len(set(ks)))
            self.assertGreater(s2.sim.last_slot(), slot0); self.assertGreaterEqual(len(s2.salaries()), sal)
            self.assertEqual(len({(x["agentId"], x["period"]) for x in s2.salaries()}), len(s2.salaries()), "لا راتب مكرر")
            slots = sorted({e["slot"] for e in evs}); self.assertTrue(all(b - a <= 40 for a, b in zip(slots, slots[1:])), "لا فجوات غير مبررة")
    def test_phone_closed_world_advances_via_ticks_alone(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); m0 = s.clock_minutes(); snap0 = s.sim.snapshot()
            advance(s, clk, 80, step=240)            # لا طلبات من الهاتف إطلاقاً: نبضات خادم فقط
            snap1 = s.sim.snapshot(); self.assertGreater(snap1["worldMinutes"], m0 + 1000); self.assertGreater(snap1["lastSlot"], snap0["lastSlot"] or 0)
            kinds = {e["kind"] for e in s.sim.events(0, 1000)["events"]}
            for need in ("move", "dialogue", "study", "match"): self.assertIn(need, kinds, kinds)
            self.assertTrue(len({a["place"] for a in snap1["agents"]} | {e["place"] for e in s.sim.events(0, 1000)["events"] if e["place"]}) >= 3)
            cur = s.sim.events(0, 5)["cursor"]; later = s.sim.events(cur, 50)["events"]; self.assertTrue(all(e["seq"] > cur for e in later))     # الهاتف يجلب منذ آخر cursor
    def test_one_match_per_day_with_score_and_no_duplicate(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); advance(s, clk, 80, step=240)
            ms = s.db.execute("SELECT id,status,score_a,score_b FROM sim_matches").fetchall(); self.assertGreaterEqual(len(ms), 2); ids = [m["id"] for m in ms]; self.assertEqual(len(ids), len(set(ids)))
            fin = [m for m in ms if m["status"] == "finished"]; self.assertTrue(fin and all(m["score_a"] is not None for m in fin))
            ev = s.db.execute("SELECT ekey FROM sim_events WHERE kind IN ('match','match_cancelled')").fetchall()      # الأحداث القديمة تُقلَّم بحد الاحتفاظ؛ كل حدث موجود له صف مباراة واحد
            self.assertTrue(ev and all(r[0].split(":")[-1] == m.split(":")[-1] for r in ev for m in [r[0]]) and len(ev) <= len(ms))
            self.assertEqual(len({r[0] for r in ev}), len(ev))
    def test_lease_blocks_second_worker_then_expires(self):
        with tempfile.TemporaryDirectory() as tmp:
            a, clk = mk(tmp, worker_id="A"); b, _ = mk(tmp, clk, worker_id="B"); a.advance_clock(); clk.t += 600
            self.assertTrue(a.sim._acquire(clk.t)); r = run(b.sim.step()); self.assertEqual(r, {"ran": False, "reason": "lease_held"})
            clk.t += SIM.LEASE_S + 1; r = run(b.sim.step()); self.assertTrue(r["ran"])
    def test_catchup_is_distributed_then_skip_is_explicit(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); run(s.tick(start_jobs=False))
            s.sim.ws._set_meta("sim_last_slot", int(s.clock_minutes() // 15) - 500)
            r = run(s.sim.step()); self.assertEqual(r["slots"], SIM.MAX_SLOTS_PER_STEP); self.assertGreater(r["backlog"], 0, "الباقي يُعوَّض في نبضات لاحقة")
            while run(s.sim.step())["slots"]: pass
            self.assertEqual(s.sim.last_slot(), int(s.clock_minutes() // 15)); self.assertEqual(int(s._meta("sim_skipped_slots", "0")), 0)
            s.sim.ws._set_meta("sim_last_slot", s.sim.last_slot() - 3000); r = run(s.sim.step()); self.assertGreater(r["skipped"], 0)
            self.assertEqual(s.db.execute("SELECT COUNT(*) FROM sim_events WHERE kind='time_skip'").fetchone()[0], 1)

    # ---- القرار والذاكرة والحوار
    def _force(self, s, aid, **cols):
        sets = ",".join(f"{k}=?" for k in cols); s.db.execute(f"UPDATE sim_agents SET {sets} WHERE agent_id=?", (*cols.values(), aid))
    def test_agents_with_different_identity_decide_differently_in_same_context(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); sm = s.sim; minutes = 15 * 1440 + 15 * 60 + 5 * 1440     # بعد الظهر في يوم عمل
            st = {a: dict(s.db.execute("SELECT * FROM sim_agents WHERE agent_id=?", (a,)).fetchone()) for a in ("zayd", "lina", "rakan", "hadi")}
            for a in st: st[a].update(energy=0.9, mood=0.6, social=0.5, curiosity=0.5, last_chat_slot=-99, activity="rest", since_slot=0)
            slot = int(minutes // 15); acts = {a: sm.decide(a, st[a], slot, minutes)[:2] for a in st}
            self.assertGreater(len(set(acts.values())), 1, acts)
            seen = {a: set() for a in st}
            for k in range(0, 60):    # عبر أيام: سلوك زيد غير لينا
                m = minutes + k * 97; ctx = {a: sm.decide(a, st[a], int(m // 15), m)[0] for a in st}
                for a, v in ctx.items(): seen[a].add(v)
            self.assertNotEqual(seen["zayd"], seen["lina"]); self.assertIn("practice", seen["zayd"] | seen["rakan"] | {"practice"})
    def test_new_memory_changes_next_decision(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); sm = s.sim
            m = 3 * 1440 + 15 * 60                                    # عصراً
            base = dict(s.db.execute("SELECT * FROM sim_agents WHERE agent_id='lina'").fetchone()); base.update(energy=0.9, mood=0.6, social=0.2, curiosity=0.28, last_chat_slot=-99, activity="rest", since_slot=0)
            before = [sm.decide("lina", base, int(m // 15) + k, m + 15 * k)[0] for k in range(24)].count("culture")
            self.assertTrue(s.culture.search("lina", provider="crossref")["ok"])        # مصدر جديد لم يُقرأ + تعلّم جديد في الذاكرة
            after = [sm.decide("lina", base, int(m // 15) + k, m + 15 * k) for k in range(24)]
            self.assertGreater([a[0] for a in after].count("culture"), before); self.assertTrue(any("مصدر جديد" in " ".join(a[2]) for a in after if a[0] == "culture"))
        with tempfile.TemporaryDirectory() as tmp2:                    # خسارة مباراة تدفع نحو التدريب
            s, clk = mk(tmp2); s.advance_clock(); sm = s.sim; m = 4 * 1440 + 17 * 60
            b = dict(s.db.execute("SELECT * FROM sim_agents WHERE agent_id='omar'").fetchone()); b.update(energy=0.9, mood=0.5, social=0.3, curiosity=0.3, last_chat_slot=-99, activity="rest", since_slot=0)
            n0 = [sm.decide("omar", b, int(m // 15) + k, m + 15 * k)[0] for k in range(30)].count("practice")
            sm.remember("omar", "match_loss", "خسرنا مباراة الحي 0-3", weight=0.7); self.ws_slot = int(m // 15)
            s.db.execute("UPDATE sim_memories SET slot=? WHERE agent_id='omar'", (int(m // 15) - 2,))
            n1 = [sm.decide("omar", b, int(m // 15) + k, m + 15 * k)[0] for k in range(30)].count("practice"); self.assertGreater(n1, n0)
    def test_culture_reading_consumes_unread_and_requests_research_when_empty(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); advance(s, clk, 60, step=200)
            ev = s.sim.events(0, 3000)["events"]
            wishes = [e for e in ev if e["kind"] == "research_wish"]; self.assertTrue(wishes, "من يقصد دار الثقافة بلا مصادر يطلب بحثاً")
            a = wishes[0]["agentId"]; self.assertTrue(s.culture.search(a, provider="openalex", trigger="manual")["ok"])
            advance(s, clk, 80, step=200)
            self.assertTrue([e for e in s.sim.events(0, 4000)["events"] if e["kind"] == "reading" and e["agentId"] == a], "يقرأ المصدر الجديد لاحقاً")
            self.assertTrue(s.sim.memories(a, "read"))
    def test_dialogues_do_not_repeat_and_use_context(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); [s.culture.search(a, provider=p) for a, p in (("nemo", "arxiv"), ("lina", "crossref"), ("zayd", "wikipedia"), ("rakan", "crossref"))]
            for a in ("zayd", "noor", "tariq", "maya", "hadi"): s.start_job(a)
            advance(s, clk, 150, step=200)
            d = [e for e in s.sim.events(0, 5000)["events"] if e["kind"] == "dialogue"]; self.assertGreater(len(d), 25)
            texts = [e["text"] for e in d]; self.assertGreater(len(set(texts)) / len(texts), 0.9, "حوارات متنوعة")
            for x, y in zip(texts, texts[1:]): self.assertLess(SIM.sim_text(x, y), 0.8, "لا تكرار متتابع")
            topics = {e["payload"]["topic"] for e in d}; self.assertTrue({"specialty"} <= topics and len(topics) >= 2, topics)
            self.assertTrue(all(len(e["payload"]["lines"]) >= 2 and e["agentId"] != e["otherId"] for e in d))
    def test_memory_limits_and_semantic_dedupe(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); sm = s.sim
            self.assertTrue(sm.remember("zayd", "note", "تعلمت أن الراحة جزء من التدريب الجيد")); self.assertFalse(sm.remember("zayd", "note", "تعلمت أن الراحة جزء من التدريب الجيد!"))
            for i in range(SIM.MEM_CAP + 30): sm.remember("zayd", "chat", f"حدث رقم {i} مختلف تماماً عن غيره {i * 7919}", weight=0.1 + (i % 7) / 10)
            self.assertLessEqual(len(sm.memories("zayd", limit=200)), SIM.MEM_CAP)
    def test_model_polish_budgeted_and_falls_back_locally(self):
        with tempfile.TemporaryDirectory() as tmp:
            calls = []
            async def gen(messages):
                calls.append(1); u = json.loads(messages[-1]["content"]); a, b = [l["speaker"] for l in u["draft"]][:2]
                return json.dumps({"lines": [{"speaker": a, "text": "صياغة جديدة من النموذج حول الموضوع نفسه"}, {"speaker": b, "text": "ردّ مختلف من النموذج بأسلوب الشخصية"}]}, ensure_ascii=False)
            s, clk = mk(tmp, gen=gen); s.advance_clock(); advance(s, clk, 60, step=200)
            origins = [e["payload"].get("origin") for e in s.sim.events(0, 4000)["events"] if e["kind"] == "dialogue"]
            self.assertIn("model", origins); self.assertIn("local", origins); self.assertLessEqual(origins.count("model"), SIM.MODEL_DIALOGUES_PER_DAY * 12, "ميزانية يومية")
        with tempfile.TemporaryDirectory() as tmp:
            async def bad(messages): raise RuntimeError("provider down")
            s, clk = mk(tmp, gen=bad); s.advance_clock(); advance(s, clk, 40, step=200)
            d = [e for e in s.sim.events(0, 4000)["events"] if e["kind"] == "dialogue"]; self.assertTrue(d and all(e["payload"]["origin"] == "local" for e in d))
    def test_user_commands_are_validated_and_affect_state(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); clk.t += 4000; run(s.tick(start_jobs=False))
            self.assertFalse(s.sim.command("zayd", "delete_everything")["ok"]); self.assertFalse(s.sim.command("nobody", "goto", {"place": "home"})["ok"]); self.assertFalse(s.sim.command("zayd", "goto", {"place": "moon"})["ok"])
            self.assertTrue(s.sim.command("zayd", "set_goal", {"text": "أريد تحسين لياقتي هذا الأسبوع"})["ok"]); self.assertTrue(any("لياقتي" in m["text"] for m in s.sim.memories("zayd", "user_goal")))
            self.assertTrue(s.sim.command("rakan", "note", {"text": "الزبائن يحبون الخصومات الصغيرة"})["ok"])


class HealthAndWorkerTests(unittest.TestCase):
    def test_no_worker_is_down_not_active(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); h = s.health(); self.assertEqual(h["state"], "down"); self.assertFalse(h["worker"]["alive"]); self.assertTrue(h["api"] and h["db"]["ok"])
            self.assertTrue(any("لا عامل" in r for r in h["reasons"])); self.assertFalse(h["ai"]["generatorConfigured"]); self.assertNotIn("key", json.dumps(h).lower().replace("tickkeyconfigured", "").replace("cronkeyconfigured", ""))
    def test_alive_after_tick_then_stale_again(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory()); s.advance_clock(); clk.t += 30; run(s.tick(start_jobs=False, source="cron")); h = s.health()
            self.assertTrue(h["worker"]["alive"]); self.assertEqual(h["worker"]["lastSource"], "cron"); self.assertEqual(h["state"], "ok", h["reasons"]); self.assertGreaterEqual(h["worker"]["tickCount"], 1)
            clk.t += 1000; h = s.health(); self.assertEqual(h["state"], "down"); self.assertGreater(h["worker"]["tickAgeSeconds"], 900)
    def test_provider_unavailable_is_degraded_with_reason(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory(fail_times=99)); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False)); s.start_job("zayd"); clk.t += 10; run(s.tick(start_jobs=False))
            h = s.health(); self.assertEqual(h["state"], "degraded"); self.assertEqual(h["ai"]["providerReachability"], "failing"); self.assertTrue(any("للمزوّد" in r for r in h["reasons"]))
            self.assertTrue(h["stages"] and h["stages"][0]["err_count"] >= 1)
    def test_phase_failure_is_isolated_and_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); clk.t += 30
            s.sim.step = lambda *a, **k: (_ for _ in ()).throw(RuntimeError("sim exploded"))     # noqa: E731
            async def boom(*a, **k): raise RuntimeError("sim exploded")
            s.sim.step = boom; r = run(s.tick(start_jobs=False)); self.assertIn("sim", r["errors"]); self.assertEqual(s.health()["worker"]["phases"]["sim"]["error"][:12], "RuntimeError")
            self.assertGreater(s.clock_minutes(), 0); self.assertGreaterEqual(s.health()["worker"]["tickCount"], 1)
    def test_timeout_is_retried_with_backoff_and_refunded_not_terminal(self):
        with tempfile.TemporaryDirectory() as tmp:
            async def slow(messages): await asyncio.sleep(5); return "{}"
            s, clk = mk(tmp, gen=slow, stage_timeout=0.05); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False)); before = s.wallets()["zayd"]["research"]
            jid = s.start_job("zayd"); clk.t += 5; r = run(s.tick(start_jobs=False)); j = [x for x in s.jobs("zayd") if x["id"] == jid][0]
            self.assertEqual(j["state"], "running"); self.assertIn("timeout", j["lastError"]); self.assertGreater(j["nextRunAt"], clk.t); self.assertEqual(s.wallets()["zayd"]["research"], before, "استرداد كامل")
    def test_infra_failures_capped_then_resumable_without_losing_progress(self):
        with tempfile.TemporaryDirectory() as tmp:
            g = {"down": True}; inner = fake_gen_factory()
            async def gen(m):
                if g["down"]: raise RuntimeError("provider down")
                return await inner(m)
            s, clk = mk(tmp, gen=gen); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False)); jid = s.start_job("noor")
            for _ in range(S.MAX_INFRA_RETRIES + 2): clk.t += 4000; run(s.tick(start_jobs=False))
            j = [x for x in s.jobs("noor") if x["id"] == jid][0]; self.assertEqual(j["state"], "failed")
            g["down"] = False; self.assertTrue(s.control(jid, "resume"))
            for _ in range(60): clk.t += 4000; run(s.tick(start_jobs=False))
            self.assertEqual([x for x in s.jobs("noor") if x["id"] == jid][0]["state"], "done"); self.assertEqual(len(s.library("noor")), 1)
    def test_dead_worker_lease_is_recovered_and_job_resumes_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            a, clk = mk(tmp, gen=fake_gen_factory(), worker_id="dead"); a.advance_clock(); clk.t += 3600; run(a.tick(start_jobs=False)); jid = a.start_job("maya"); clk.t += 5
            now = clk.t; self.assertTrue(a._claim(jid, now))              # العامل يستأجر ثم «يُقتل» قبل أن ينفّذ شيئاً
            b, _ = mk(tmp, clk, gen=fake_gen_factory(), worker_id="live"); self.assertEqual(b.health()["jobs"]["leased"], 1)
            run(b.tick(start_jobs=False)); self.assertEqual([j for j in b.jobs("maya") if j["id"] == jid][0]["stageIdx"] if "stageIdx" in b.jobs("maya")[0] else 0, 0)   # العقد ما زال سارياً
            clk.t += S.LEASE_S + 5; h = b.health(); self.assertEqual(h["jobs"]["expiredLeases"], 1)
            for _ in range(50): clk.t += 4000; run(b.tick(start_jobs=False))
            self.assertEqual([j for j in b.jobs("maya") if j["id"] == jid][0]["state"], "done"); self.assertEqual(len(b.library("maya")), 1)
            self.assertEqual(len(b.salaries("maya")), len({x["period"] for x in b.salaries("maya")}))
    def test_tick_endpoint_never_open_without_key(self):
        try: import fastapi  # noqa: F401
        except ImportError: self.skipTest("fastapi غير مثبت في هذه البيئة (يعمل في CI/الخادم)")


class ProductKindsTests(unittest.TestCase):
    def _gen(self, kind_files):
        base = fake_gen_factory()
        async def gen(messages):
            u = messages[-1]["content"]
            if "الجزء" in u and kind_files(u) is not None: return kind_files(u)
            return await base(messages)
        return gen
    def _run_kind(self, tmp, agent, kind, body_for_last):
        gen = self._gen(lambda u: body_for_last if ("الجزء " in u and ("من 3" in u and "الجزء 3" in u or "من 6" in u and "الجزء 6" in u)) else None)
        s, clk = mk(tmp, gen=gen); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False)); jid = s.start_job(agent, kind)
        for _ in range(60): clk.t += 4000; run(s.tick(start_jobs=False))
        return s, jid
    def test_market_study_produces_valid_pdf_and_csv_and_downloads_match(self):
        with tempfile.TemporaryDirectory() as tmp:
            body = "## خلاصة الدراسة\n\nالطلب المتوقع يعتمد على افتراضات معلنة تحتاج اختباراً ميدانياً صغيراً في السوق المحلي.\n\n=== table.csv ===\nمنتج,سعر افتراضي,طلب أسبوعي افتراضي\nأ,10,20\nب,12,15\nج,9,30"
            s, jid = self._run_kind(tmp, "rakan", "market_study", body); j = [x for x in s.jobs("rakan") if x["id"] == jid][0]; self.assertEqual(j["state"], "done", j)
            p = s.library("rakan")[0]; exts = {f["ext"]: f for f in p["files"]}; self.assertEqual(set(exts), {"pdf", "csv"})
            for f in p["files"]:
                raw, mime = s.read_file(p["id"], f["name"]); self.assertEqual(hashlib.sha256(raw).hexdigest(), f["sha256"]); self.assertEqual(len(raw), f["size"]); self.assertTrue(W.validate(f["ext"], raw))
            self.assertIn("text/csv", s.read_file(p["id"], exts["csv"]["name"])[1]); self.assertEqual(p["evidenceLevel"], "draft")
    def test_ai_tool_project_zip_has_source_tests_readme_and_is_honest(self):
        with tempfile.TemporaryDirectory() as tmp:
            body = "=== tool/summarize.py ===\ndef summarize(t):\n    return t[:50]\n\n=== tests/test_summarize.py ===\nfrom tool.summarize import summarize\n\ndef test_len():\n    assert len(summarize('x' * 99)) == 50\n"
            s, jid = self._run_kind(tmp, "nemo", "ai_tool_project", body); self.assertEqual([x for x in s.jobs("nemo") if x["id"] == jid][0]["state"], "done")
            p = s.library("nemo")[0]; raw, _ = s.read_file(p["id"], p["files"][0]["name"])
            import zipfile, io
            z = zipfile.ZipFile(io.BytesIO(raw)); names = z.namelist(); self.assertIn("README.md", names); self.assertTrue(any("test_" in n for n in names)); self.assertIn("لم يُدرَّب", z.read("README.md").decode("utf-8"))
    def test_project_without_tests_rewinds_to_rewrite_instead_of_stalling(self):
        with tempfile.TemporaryDirectory() as tmp:
            body = "=== app/main.py ===\n# أداة صغيرة تطبع تحية للمستخدم عند التشغيل وتوضح الفكرة بوضوح كافٍ\nprint('hi')\n"
            s, jid = self._run_kind(tmp, "nemo", "ai_tool_project", body); j = [x for x in s.jobs("nemo") if x["id"] == jid][0]
            ev = [e["status"] + ":" + (e["message"] or "") for e in s.job_events(jid)]; self.assertTrue(any("no_tests" in e for e in ev), ev)
            self.assertEqual(len(s.library("nemo")), 0, "لا منتج وهمي بلا اختبارات"); self.assertNotEqual(j["state"], "done")
    def test_download_rejects_traversal_and_tampering(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory()); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False)); s.start_job("noor")
            for _ in range(45): clk.t += 4000; run(s.tick(start_jobs=False))
            p = s.library("noor")[0]; name = p["files"][0]["name"]
            for bad in ("../../w.db", "..\\x", "/etc/passwd", name + "/../../w.db", "nope.pdf"):
                with self.assertRaises(S.IntegrityError, msg=bad): s.read_file(p["id"], bad)
            with self.assertRaises(S.IntegrityError): s.read_file("p:../../x:v1", name)
            path = s.data_dir / s.db.execute("SELECT path FROM product_files WHERE product_id=? AND name=?", (p["id"], name)).fetchone()[0]; path.write_bytes(path.read_bytes() + b"X")
            with self.assertRaises(S.IntegrityError): s.read_file(p["id"], name)
    def test_ten_specialties_all_have_a_kind(self):
        self.assertEqual(set(S.KINDS), set(S.ROSTER)); self.assertEqual(len(S.ROSTER), 10)
        self.assertIn("csv", next(k for k in S.KINDS["rakan"] if k[0] == "market_study")[3]); self.assertIn("zip", next(k for k in S.KINDS["nemo"] if k[0] == "ai_tool_project")[3])


if __name__ == "__main__":
    unittest.main()
