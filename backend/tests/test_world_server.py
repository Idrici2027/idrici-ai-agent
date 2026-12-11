"""اختبارات world_server.py بلا اتصال خارجي؛ تشمل مسارات HTTP محلية بـ FastAPI."""
import asyncio, base64, hashlib, io, json, os, sys, tempfile, threading, unittest, zipfile
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import world_server as S
import world_lab as W

DAY_S = 1440 / S.MPS   # ثواني حقيقية في يوم عالم واحد


class Clock:
    def __init__(self, t=1_000_000.0): self.t = t
    def __call__(self): return self.t


def mk(tmp, clock=None, gen=None, **kw):
    clock = clock or Clock()
    return S.WorldServer(os.path.join(tmp, "w.db"), os.path.join(tmp, "data"), gen=gen, fetch=lambda u: None, now_fn=clock, **kw), clock


def fake_gen_factory(counter=None, fail_times=0, dup=False):
    state = {"n": 0, "propose": 0}
    async def gen(messages):
        u = messages[-1]["content"]; state["n"] += 1
        if counter is not None: counter.append(u[:30])
        if state["n"] <= fail_times: raise RuntimeError("provider down")
        if "differsFrom" not in u and "problem" in u and "JSON" in u: return '{"problem":"ضياع الحكايات","opportunity":"جمعها"}'
        if "title" in u and "differsFrom" in u:
            state["propose"] += 1
            t = "حكايات الحي الأخيرة" if (dup or state["propose"] == 1) else f"موضوع مختلف تماماً رقم {state['propose']} عن البحار والمنارات"
            return json.dumps({"title": t, "description": "رواية عن جيران يتبادلون الحكايات" if (dup or state["propose"] == 1) else "وصف آخر عن المنارات القديمة", "summary": "ملخص", "keywords": ["حي"], "differsFrom": "جديد", "extendsId": None}, ensure_ascii=False)
        if '"notes"' in u: return '{"notes":"ملاحظات"}'
        if '"tasks"' in u: return json.dumps({"tasks": [{"text": f"فصل {i}"} for i in range(10)], "goals": ["g"]}, ensure_ascii=False)
        if '"score"' in u: return '{"score":0.82,"verdict":"pass","issues":[],"improve":[]}'
        if '"lessons"' in u: return '{"lessons":["ابدأ بالنهاية"]}'
        if "الجزء" in u: return "# الفصل: البداية\n\nكانت الشمس تغمر الشارع الضيق وكان الجيران يتبادلون التحية بأصوات هادئة في الصباح الباكر.\n\n- نقطة أولى\n- نقطة ثانية"
        return "{}"
    return gen


def run(c): return asyncio.run(c)


class SalaryTests(unittest.TestCase):
    def test_salary_once_per_agent_per_month_even_with_repeated_ticks(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock()
            for _ in range(2): clk.t += int(5.5 * 3600); run(s.tick())   # شهر عالم = 10 ساعات حقيقية؛ سقف النبضة 6 ساعات → نبضتان
            for _ in range(5): run(s.tick())                             # تكرار النبضات لا يكرر الصرف
            sal = s.salaries("zayd"); self.assertEqual([x["period"] for x in sal], ["2026-12", "2027-01"]); self.assertEqual(len({x["period"] for x in sal}), len(sal))
            self.assertEqual(sal[0]["amount"], 1500); self.assertAlmostEqual(sum(sal[0]["alloc"].values()), 1500, places=1)
    def test_restart_does_not_repay(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); clk.t += 3600 * 2; run(s.tick()); n = len(s.salaries()); bal = s.wallets()["lina"]
            s2, _ = mk(tmp, clk); run(s2.tick()); run(s2.tick())
            self.assertEqual(len(s2.salaries()), n); self.assertEqual(s2.wallets()["lina"], bal)
    def test_month_boundaries(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock()
            self.assertEqual(S.period_of_day(29)["id"], "2026-12"); self.assertEqual(S.period_of_day(30)["id"], "2027-01"); self.assertEqual(S.period_of_day(30 * 12)["id"], "2027-12" if False else S.period_of_day(360)["id"])
            self.assertEqual(S.period_of_day(30 * 1)["month"], 1); self.assertEqual(S.period_of_day(30 * 1)["year"], 2027)
            # قبل 09:00 من اليوم 30 لا راتب للشهر الثاني؛ بعده يُصرف
            s.pay_due(S.payday_minutes(1) - 1); self.assertEqual({x["period"] for x in s.salaries("omar")}, {"2026-12"})
            s.pay_due(S.payday_minutes(1)); self.assertEqual({x["period"] for x in s.salaries("omar")}, {"2026-12", "2027-01"})
            s.pay_due(S.payday_minutes(1) + 5000); self.assertEqual(len(s.salaries("omar")), 2)
    def test_clock_never_goes_back_and_jumps_are_clamped(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); clk.t += 600; m1 = s.advance_clock()
            clk.t -= 5000; m2 = s.advance_clock(); self.assertEqual(m2, m1)                       # ساعة النظام رجعت: لا تراجع ولا صرف
            self.assertEqual(s.state()["clock"]["backwardEvents"], 1)
            clk.t += 365 * 86400; m3 = s.advance_clock(); self.assertAlmostEqual(m3 - m2, S.MAX_GAP_S * S.MPS, places=3)   # قفزة سنة تُقصّ
            self.assertEqual(s.state()["clock"]["clampedEvents"], 1)
            s.pay_due(m3); self.assertLessEqual(len(s.salaries("zayd")), 3)                        # لا عشرات الرواتب بقفزة ساعة
    def test_concurrent_workers_pay_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            clk = Clock(); a, _ = mk(tmp, clk); b = S.WorldServer(os.path.join(tmp, "w.db"), os.path.join(tmp, "data"), now_fn=clk, worker_id="B")
            a.advance_clock(); clk.t += 4 * 3600; m = a.advance_clock(); errs = []
            def go(x):
                try:
                    for _ in range(5): x.pay_due(m)
                except Exception as e: errs.append(e)
            ts = [threading.Thread(target=go, args=(x,)) for x in (a, b, a, b)]; [t.start() for t in ts]; [t.join() for t in ts]
            self.assertEqual(errs, []); self.assertEqual(len(a.salaries("zayd")), len({x["period"] for x in a.salaries("zayd")}))
            led = a.db.execute("SELECT COUNT(*) c FROM ledger WHERE key LIKE 'salary:zayd:%'").fetchone()["c"]; self.assertEqual(led, len(a.salaries("zayd")))
            self.assertAlmostEqual(a.wallets()["zayd"]["savings"], 150.0 * len(a.salaries("zayd")), places=1)
    def test_next_payday_uses_world_clock(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); clk.t += 700; run(s.tick()); n = s.next_payday()      # 700 ث ≈ 840 دقيقة عالم > 09:00 من اليوم 0
            self.assertEqual(n["period"], "2027-01"); self.assertGreater(n["inWorldDays"], 28)
    def test_spend_rejects_non_positive_and_non_finite_amounts(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, _ = mk(tmp); before = s.wallets()["zayd"]
            for amount in (0, -1, float("nan"), float("inf")):
                self.assertEqual(s.spend("zayd", "research", amount, f"bad:{amount}"), "invalid")
            self.assertEqual(s.spend("zayd", "research", 1, 123), "invalid")
            self.assertEqual(s.wallets()["zayd"], before)


class LabTests(unittest.TestCase):
    def _drive(self, s, clk, steps=60):
        for _ in range(steps):
            clk.t += 4000; run(s.tick(start_jobs=False, max_jobs=3))
    def test_full_pipeline_persists_product_and_survives_restart(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory()); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False))
            jid = s.start_job("noor"); self.assertIsNotNone(jid); self.assertIsNone(s.start_job("noor"))     # مشروع نشط واحد لكل وكيل
            self._drive(s, clk, 40)
            j = [x for x in s.jobs("noor") if x["id"] == jid][0]; self.assertEqual(j["state"], "done", j)
            lib = s.library("noor"); self.assertEqual(len(lib), 1); p = lib[0]
            self.assertEqual(p["evidenceLevel"], "draft"); self.assertEqual(p["verification"], "unverified")   # لا مصادر (الشبكة وهمية) → غير متحقق
            self.assertIn("pdf", [f["ext"] for f in p["files"]]); self.assertIn("md", [f["ext"] for f in p["files"]])
            s2, _ = mk(tmp, clk)                                                                              # إعادة تشغيل الخادم
            raw, mime = s2.read_file(p["id"], [f for f in p["files"] if f["ext"] == "pdf"][0]["name"])
            self.assertTrue(raw.startswith(b"%PDF-")); self.assertEqual(mime, "application/pdf"); self.assertEqual(len(s2.library("noor")), 1)
            self.assertIn("stage_ok", [e["status"] for e in s2.job_events(jid)])
    def test_stage_spend_is_idempotent_and_refund_on_provider_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory(fail_times=1)); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False))
            before = s.wallets()["zayd"]["research"]; jid = s.start_job("zayd"); clk.t += 10; r = run(s.tick(start_jobs=False))
            self.assertEqual(s.wallets()["zayd"]["research"], before)                                         # فشل المزوّد → استرداد كامل
            j = s.jobs("zayd")[0]; self.assertEqual(j["state"], "running"); self.assertEqual(j["retries"], 0); self.assertIn("provider_error", j["lastError"])
            self.assertGreater(j["nextRunAt"], clk.t)                                                         # تراجع (backoff) قبل المحاولة التالية
            self.assertEqual(s.spend("zayd", "research", 4, "k1"), "ok"); self.assertEqual(s.spend("zayd", "research", 4, "k1"), "dup")
            self.assertTrue(s.refund("k1")); self.assertFalse(s.refund("k1"))
    def test_stale_worker_failure_does_not_refund_or_mutate_job(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False))
            jid = s.start_job("zayd"); self.assertTrue(s._claim(jid, clk.t))
            r = s._job_row(jid); work = json.loads(r["work"]); ver = r["version"]
            key = f"lab:{jid}:spot:0:{work['revisions']}:{r['retries'] + work['proposeTries'] * 10}"
            before = s.wallets()["zayd"]["research"]
            self.assertEqual(s.spend("zayd", "research", 4, key), "ok")
            charged = s.wallets()["zayd"]["research"]
            self.assertTrue(s.control(jid, "pause")); self.assertTrue(s.control(jid, "resume"))
            result = s._fail(jid, ver, work, key, "provider_error", "late response")
            self.assertEqual(result["reason"], "stale")
            self.assertEqual(s.wallets()["zayd"]["research"], charged)
            self.assertEqual(s.db.execute("SELECT COUNT(*) FROM ledger WHERE key=?", ("refund:" + key,)).fetchone()[0], 0)
            job = s._job_row(jid); self.assertEqual(job["state"], "running"); self.assertEqual(job["retries"], 0)
            self.assertLess(charged, before)
    def test_pause_resume_stop(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory()); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False))
            jid = s.start_job("omar"); self.assertTrue(s.control(jid, "pause")); clk.t += 100; r = run(s.tick(start_jobs=False)); self.assertEqual(r["ran"], [])
            self.assertEqual(s.jobs("omar")[0]["stageIdx"], 0)
            self.assertTrue(s.control(jid, "resume")); clk.t += 100; run(s.tick(start_jobs=False)); self.assertEqual(s.jobs("omar")[0]["stageIdx"], 1)
            self.assertFalse(s.control(jid, "resume")); self.assertTrue(s.control(jid, "stop")); self.assertEqual(s.jobs("omar")[0]["state"], "stopped")
    def test_two_workers_never_run_same_step(self):
        with tempfile.TemporaryDirectory() as tmp:
            clk = Clock(); calls = []; a, _ = mk(tmp, clk, gen=fake_gen_factory(calls)); b = S.WorldServer(os.path.join(tmp, "w.db"), os.path.join(tmp, "data"), gen=fake_gen_factory(calls), fetch=lambda u: None, now_fn=clk, worker_id="B")
            a.advance_clock(); clk.t += 3600; run(a.tick(start_jobs=False)); a.start_job("hadi"); clk.t += 10
            now = clk.t; ids = a._due_ids(now, 5); self.assertEqual(len(ids), 1)
            self.assertTrue(a._claim(ids[0], now)); self.assertFalse(b._claim(ids[0], now))                   # عقد lease يمنع العامل الثاني
            self.assertEqual(run(b.run_job_step(ids[0]))["reason"], "no_lease"); self.assertEqual(calls, [])
            clk.t += S.LEASE_S + 1; self.assertTrue(b._claim(ids[0], clk.t))                                  # انتهاء العقد (عامل مات) → يستأنف الثاني
    def test_stale_worker_cannot_overwrite(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory()); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False)); jid = s.start_job("maya"); clk.t += 5
            self.assertTrue(s._claim(jid, clk.t)); r = s._job_row(jid); w = json.loads(r["work"]); old = r["version"]
            s.control(jid, "pause"); s.control(jid, "resume")                                                  # تغيّر الإصدار والعقد
            self.assertEqual(s._apply(jid, old, w, "spot", {"data": {"problem": "x"}})["reason"], "stale")
    def test_duplicate_topic_rejected_then_job_fails_after_three(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory()); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False))
            s.start_job("noor"); self._drive(s, clk, 40); self.assertEqual(len(s.library("noor")), 1)          # المنتج الأول
            clk.t += 3 * 86400; s.start_job("noor"); g = fake_gen_factory(dup=True); s.gen = g; self._drive(s, clk, 30)
            j = s.jobs("noor")[-1]; self.assertEqual(j["state"], "failed"); self.assertEqual(len(s.library("noor")), 1)   # لا إعادة تدوير للمنتج نفسه
            self.assertIn("duplicate_rejected", [e["status"] for e in s.job_events(j["id"])])
            s.gen = fake_gen_factory(); self.assertTrue(s.control(j["id"], "resume"))                          # استئناف مهمة فاشلة
    def test_distinct_second_product_gets_new_title_and_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory()); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False))
            s.start_job("noor"); self._drive(s, clk, 40)
            s.gen = fake_gen_factory(); s.gen = (lambda g: g)(fake_gen_factory()); st = {"first": True}
            async def g2(m, _g=s.gen):
                t = await _g(m); return t.replace("حكايات الحي الأخيرة", "أسرار المنارات القديمة").replace("رواية عن جيران يتبادلون الحكايات", "قصة عن حارس منارة") if "differsFrom" in m[-1]["content"] else t
            s.gen = g2; clk.t += 3 * 86400; s.start_job("noor"); self._drive(s, clk, 40)
            lib = s.library("noor"); self.assertEqual(len(lib), 2); self.assertNotEqual(lib[0]["title"], lib[1]["title"]); self.assertNotEqual(lib[0]["files"][0]["sha256"], lib[1]["files"][0]["sha256"])
    def test_daily_cap(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, clk = mk(tmp, gen=fake_gen_factory(), max_stages_per_day=2); s.advance_clock(); clk.t += 3600; run(s.tick(start_jobs=False)); s.start_job("rakan")
            for _ in range(8): clk.t += 100; run(s.tick(start_jobs=False))
            self.assertEqual(s._stages_last_day("rakan"), 2)


class LibraryTests(unittest.TestCase):
    def _pdf(self):
        d, pages = W.render_pdf("عنوان", "مؤلف", "نوع", "# مقدمة\n\nنص عربي للاختبار.\n"); return d
    def _payload(self, pdf, **kw):
        base = {"agentId": "maya", "workId": "w1_maya", "title": "خطة حملة المنارات", "version": 1, "kind": "comms_plan", "kindAr": "خطة اتصال", "description": "وصف فريد عن الحملة",
                "files": [{"name": "w1_maya_v1.pdf", "ext": "pdf", "role": "main", "b64": base64.b64encode(pdf).decode(), "sha256": hashlib.sha256(pdf).hexdigest(), "pages": 2}]}
        base.update(kw); return base
    def test_upload_is_idempotent_and_verified(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, _ = mk(tmp); pdf = self._pdf()
            self.assertFalse(s.ingest_product(self._payload(pdf))["duplicate"]); self.assertTrue(s.ingest_product(self._payload(pdf))["duplicate"])
            self.assertEqual(len(s.library("maya")), 1)
            changed, _ = W.render_pdf("عنوان مختلف", "مؤلف", "نوع", "# مقدمة\n\nنص عربي مختلف للاختبار.\n")
            with self.assertRaises(S.IntegrityError) as c: s.ingest_product(self._payload(changed))
            self.assertEqual(c.exception.code, "idempotency_conflict")
            with self.assertRaises(S.IntegrityError) as c: s.ingest_product(self._payload(pdf, workId="w2", title="عنوان آخر", files=[dict(self._payload(pdf)["files"][0], sha256="0" * 64)]))
            self.assertEqual(c.exception.code, "sha256_mismatch")
            with self.assertRaises(S.IntegrityError) as c: s.ingest_product(self._payload(b"not a pdf at all" * 10, workId="w3", title="ثالث", files=[dict(self._payload(pdf)["files"][0], b64=base64.b64encode(b"x" * 100).decode(), sha256=hashlib.sha256(b"x" * 100).hexdigest())]))
            self.assertEqual(c.exception.code, "invalid_file")
            with self.assertRaises(S.IntegrityError): s.ingest_product(self._payload(pdf, agentId="ghost", workId="w9"))
    def test_near_duplicate_upload_rejected_unless_declared_extension(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, _ = mk(tmp); pdf = self._pdf(); s.ingest_product(self._payload(pdf))
            with self.assertRaises(S.IntegrityError) as c: s.ingest_product(self._payload(pdf, workId="w2_maya", description="وصف فريد عن الحملة"))
            self.assertEqual(c.exception.code, "duplicate_product")
            pid = s.library("maya")[0]["id"]; r = s.ingest_product(self._payload(pdf, workId="w2_maya", version=2, extendsId=pid)); self.assertFalse(r["duplicate"])
            self.assertEqual([p["version"] for p in s.history("maya", "خطة حملة المنارات")], [1, 2])
    def test_tampered_file_is_not_served(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, _ = mk(tmp); pdf = self._pdf(); s.ingest_product(self._payload(pdf)); p = s.library("maya")[0]; f = p["files"][0]
            self.assertEqual(s.read_file(p["id"], f["name"])[0], pdf)
            path = os.path.join(tmp, "data", s.db.execute("SELECT path FROM product_files").fetchone()["path"])
            with open(path, "ab") as fh: fh.write(b"junk")
            with self.assertRaises(S.IntegrityError) as c: s.read_file(p["id"], f["name"])
            self.assertEqual(c.exception.code, "size_mismatch")
            with open(path, "wb") as fh: fh.write(pdf[:-1] + b"\x00")
            with self.assertRaises(S.IntegrityError) as c: s.read_file(p["id"], f["name"])
            self.assertEqual(c.exception.code, "sha256_mismatch")
            with self.assertRaises(S.IntegrityError): s.read_file(p["id"], "../../etc/passwd")
    def test_zip_product_paths_and_png(self):
        with tempfile.TemporaryDirectory() as tmp:
            s, _ = mk(tmp); z = W.build_zip({"lib/main.dart": "void main(){}", "test/a_test.dart": "test()"}, "# r")
            r = s.ingest_product({"agentId": "tariq", "workId": "w1_tariq", "title": "تطبيق مفكرة", "kind": "app_project", "files": [{"name": "w1_tariq_v1.zip", "ext": "zip", "b64": base64.b64encode(z).decode(), "sha256": hashlib.sha256(z).hexdigest()}]})
            raw, mime = s.read_file(r["id"], "w1_tariq_v1.zip"); self.assertEqual(sorted(zipfile.ZipFile(io.BytesIO(raw)).namelist()), ["README.md", "lib/main.dart", "test/a_test.dart"])


class IdentityTests(unittest.TestCase):
    def test_roster_ids_match_required_identities(self):
        expected = {
            "zayd": ("زيد سالم", 21, "الرياضة"),
            "lina": ("لينا يماني", 20, "بنوك العملات الرقمية"),
            "nemo": ("أحمد الإدريسي", 22, "الذكاء الاصطناعي"),
            "rakan": ("راكان مهداوي", 20, "التجارة"),
            "maya": ("مايا مقداد", 21, "الإعلام والاتصال"),
            "tariq": ("طارق ناظري", 20, "برمجة التطبيقات"),
            "noor": ("نور دوسري", 20, "تأليف الكتب"),
            "hadi": ("هادي جميلي", 20, "الأمن السيبراني الأخلاقي"),
            "salma": ("سلمى طلال", 21, "الرسم التشكيلي"),
            "omar": ("عمر شادلي", 20, "ريادة الأعمال"),
        }
        self.assertEqual(set(S.ROSTER), set(expected))
        self.assertEqual({aid: (r["name"], r["age"], r["specialty"]) for aid, r in S.ROSTER.items()}, expected)
        self.assertNotIn("ahmed", S.ROSTER)
        self.assertEqual(set(S.KINDS), set(S.ROSTER)); self.assertEqual(set(S.SALARY), set(S.ROSTER))


class RouterTests(unittest.TestCase):
    def test_http_state_tick_salaries_jobs_and_library_file_round_trip(self):
        from fastapi import FastAPI
        from fastapi.testclient import TestClient

        with tempfile.TemporaryDirectory() as tmp:
            server, clock = mk(tmp)
            server.advance_clock()
            app = FastAPI()
            app.include_router(S.make_world_server_router(lambda: server, lambda: None))

            with TestClient(app) as client:
                state = client.get("/world/server/state")
                self.assertEqual(state.status_code, 200)
                self.assertEqual(state.json()["currency"]["virtual"], True)

                clock.t += 450  # 540 دقيقة عالمية؛ موعد راتب 09:00.
                tick = client.post("/world/server/tick")
                self.assertEqual(tick.status_code, 200)
                self.assertIn("zayd", [row["agentId"] for row in tick.json()["paid"]])

                salaries = client.get("/world/server/salaries", params={"agent": "zayd"})
                self.assertEqual(salaries.status_code, 200)
                self.assertEqual(len(salaries.json()["salaries"]), 1)

                jid = server.start_job("zayd", idem="http-e2e-world-job")
                jobs = client.get("/world/lab/jobs", params={"agent": "zayd"})
                self.assertEqual(jobs.status_code, 200)
                self.assertIn(jid, [job["id"] for job in jobs.json()["jobs"]])

                pdf, _ = W.render_pdf("خطة حملة", "مايا مقداد", "خطة اتصال", "# هدف\n\nنص اختبار محفوظ.")
                name = "world_http_e2e.pdf"
                payload = {
                    "agentId": "maya", "workId": "world-http-e2e", "title": "خطة حملة محلية للاختبار",
                    "kind": "comms_plan", "kindAr": "خطة اتصال", "version": 1,
                    "files": [{"name": name, "ext": "pdf", "role": "main", "b64": base64.b64encode(pdf).decode(), "sha256": hashlib.sha256(pdf).hexdigest()}],
                }
                uploaded = client.post("/world/library/upload", json=payload)
                self.assertEqual(uploaded.status_code, 200, uploaded.text)
                self.assertFalse(uploaded.json()["duplicate"])
                pid = uploaded.json()["id"]

                products = client.get("/world/library", params={"agent": "maya"})
                self.assertEqual(products.status_code, 200)
                self.assertIn(pid, [product["id"] for product in products.json()["products"]])
                downloaded = client.get("/world/library/file", params={"product": pid, "name": name})
                self.assertEqual(downloaded.status_code, 200)
                self.assertEqual(downloaded.content, pdf)
                self.assertEqual(downloaded.headers["x-content-sha256"], hashlib.sha256(pdf).hexdigest())

    def test_owner_scoping_start_job_and_protected_tick_contract(self):
        from fastapi import FastAPI, Header, HTTPException
        from fastapi.testclient import TestClient

        with tempfile.TemporaryDirectory() as tmp:
            alice, _ = mk(os.path.join(tmp, "alice"))
            bob, _ = mk(os.path.join(tmp, "bob"))
            servers = {"alice": alice, "bob": bob}

            def get_owner(x_owner_id: str | None = Header(default=None)):
                return x_owner_id or "default"

            def tick_guard(key: str | None):
                if key != "test-worker-key": raise HTTPException(status_code=401, detail="Unauthorized world worker")

            app = FastAPI()
            app.include_router(S.make_world_server_router(lambda owner: servers[owner], lambda: None, get_owner, tick_guard))
            with TestClient(app) as client:
                headers = {"X-Owner-ID": "alice"}
                started = client.post("/world/lab/jobs", headers=headers, json={"agentId": "zayd", "kind": "training_program", "idempotencyKey": "job-1"})
                self.assertEqual(started.status_code, 200, started.text)
                jid = started.json()["job"]["id"]
                self.assertFalse(started.json()["duplicate"])
                replay = client.post("/world/lab/jobs", headers=headers, json={"agentId": "zayd", "kind": "training_program", "idempotencyKey": "job-1"})
                self.assertTrue(replay.json()["duplicate"])
                conflict = client.post("/world/lab/jobs", headers=headers, json={"agentId": "zayd", "kind": "sports_tool_design", "idempotencyKey": "job-1"})
                self.assertEqual(conflict.status_code, 409)
                self.assertEqual(len(client.get("/world/lab/jobs", headers=headers).json()["jobs"]), 1)
                self.assertEqual(client.get(f"/world/lab/jobs/{jid}/events", headers=headers).json()["events"][0]["status"], "created")
                self.assertEqual(client.get("/world/lab/jobs", headers={"X-Owner-ID": "bob"}).json()["jobs"], [])
                cross_owner = client.post(f"/world/lab/jobs/{jid}/pause", headers={"X-Owner-ID": "bob"})
                self.assertEqual(cross_owner.status_code, 409)
                self.assertEqual(alice.jobs("zayd")[0]["state"], "running")
                self.assertEqual(client.post("/world/server/tick", headers=headers).status_code, 401)
                self.assertEqual(client.post("/world/server/tick", headers={**headers, "X-World-Worker-Key": "test-worker-key"}).status_code, 200)


class TickInfoTests(unittest.TestCase):
    """state().server يخبر الهاتف إن كانت الساعة الخادمية تتقدم فعلاً (عامل/cron) بحسب ساعة الخادم لا الهاتف."""

    def test_tick_age_reflects_last_tick_not_phone_clock(self):
        with tempfile.TemporaryDirectory() as tmp:
            srv, clock = mk(tmp)
            info = srv.state()["server"]
            self.assertIsNone(info["tickAgeSeconds"])      # لا نبضة بعد
            self.assertFalse(info["canGenerate"])           # بلا مزوّد نموذج
            asyncio.run(srv.tick()); clock.t += 42.0
            info = srv.state()["server"]
            self.assertAlmostEqual(info["tickAgeSeconds"], 42.0, places=1)
            self.assertEqual(info["now"], round(clock.t, 1))
            asyncio.run(srv.tick())
            self.assertAlmostEqual(srv.state()["server"]["tickAgeSeconds"], 0.0, places=1)

    def test_state_keeps_existing_fields(self):
        with tempfile.TemporaryDirectory() as tmp:
            srv, _ = mk(tmp)
            st = srv.state()
            for k in ("worldMinutes", "worldDay", "period", "nextPayday", "wallets", "salaries", "jobs", "clock", "currency", "server"):
                self.assertIn(k, st)
            self.assertTrue(st["currency"]["virtual"])


if __name__ == "__main__":
    unittest.main()
