"""اختبارات world_lab.py بلا شبكة وبلا FastAPI (مزوّد النموذج والشبكة وهميان). تشغيل: python -m unittest backend/tests/test_world_lab.py"""
import asyncio, base64, io, json, os, sys, unittest, zipfile
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import world_lab as W

AGENT = {"id": "noor", "name": "نور دوسري", "specialty": "تأليف الكتب", "personality": "راوية", "style": "حيوي", "values": ["الصداقة"]}


def fake_gen_factory(log=None):
    async def gen(messages):
        u = messages[-1]["content"]
        if log is not None: log.append(messages)
        if "differsFrom" not in u and "JSON" in u and "problem" in u: return '```json\n{"problem":"ضياع الحكايات","opportunity":"جمعها"}\n```'
        if "title" in u and "differsFrom" in u: return json.dumps({"title": "حكايات الحي الأخيرة", "description": "رواية عن جيران يتبادلون الحكايات", "summary": "ملخص", "keywords": ["حي", "حكايات"], "differsFrom": "جديد", "extendsId": None}, ensure_ascii=False)
        if '"notes"' in u: return '{"notes":"ملاحظات"}'
        if '"tasks"' in u: return json.dumps({"tasks": [{"text": f"فصل {i}"} for i in range(3)], "goals": ["g"]}, ensure_ascii=False)
        if '"score"' in u: return '{"score":0.82,"verdict":"pass","issues":["إطالة"],"improve":["اختصر"]}'
        if '"lessons"' in u: return '{"lessons":["ابدأ بالنهاية"]}'
        if '"style"' in u and "palette" in u: return '{"style":"layered_waves","palette":["#1b3a5c","#e8a33d","#c8553d","#f2ead3"],"statement":"موجات الضوء على الحي.","technique":"x"}'
        if "الجزء" in u: return "# الفصل الأول: البداية\n\nكانت الشمس تغمر الشارع الضيق، وكان الجيران يتبادلون التحية بأصوات هادئة. - هذا اختبار 12 للأرقام و ABC.\n\nفي المساء جلست نور تدوّن ما سمعته من الحكايات القديمة عن الحي والناس.\n\n- نقطة أولى\n- نقطة ثانية"
        return "{}"
    return gen


class T(unittest.TestCase):
    def test_shaping(self):
        self.assertEqual(W.shape_ar("لا"), "\uFEFB")                       # ligature lam-alef
        self.assertEqual(W.shape_ar("بيت")[0], "\uFE91")                    # beh initial
        self.assertEqual(W.shape_ar("ب"), "\uFE8F")                         # isolated
        self.assertEqual(W.shape_ar("ور")[0], "\uFEED")                     # waw (right-joining) isolated at start
        self.assertEqual(W.shape_ar("كَتَبَ"), W.shape_ar("كتب"))           # tashkeel stripped
    def test_visual_keeps_ltr_runs(self):
        v = W.visual_line("الفصل 12 من ABC"); self.assertIn("12", v); self.assertIn("ABC", v)
        self.assertTrue(v.index("ABC") < v.index("12"))                     # RTL order: later logical words appear to the left
    def test_pdf_validates_and_has_pages(self):
        data, pages = W.render_pdf("عنوان تجريبي", "مؤلف", "رواية", "# مقدمة\n\n" + "نص عربي طويل جداً لاختبار التفاف الأسطر. " * 120 + "\n\n- بند\n", [{"title": "ويكيبيديا", "url": "https://ar.wikipedia.org/wiki/x", "accessedAt": "2026-12-08", "verified": True}], ["ملاحظة"])
        self.assertTrue(W.validate("pdf", data)); self.assertGreaterEqual(pages, 3)
        open("/tmp/wl_test.pdf", "wb").write(data)
    def test_painting_is_original_and_deterministic(self):
        a = W.render_painting({"style": "radial_burst", "palette": ["#112233", "#aa5500"]}, "w1"); b = W.render_painting({"style": "radial_burst", "palette": ["#112233", "#aa5500"]}, "w1"); c = W.render_painting({"style": "radial_burst", "palette": ["#112233", "#aa5500"]}, "w2")
        self.assertEqual(a, b); self.assertNotEqual(a, c); self.assertTrue(W.validate("png", a)); self.assertTrue(W.validate("jpg", W.jpg_preview(a)))
    def test_parse_files_rejects_unsafe(self):
        fl = W.parse_files(["=== lib/main.dart ===\nvoid main(){}\n=== ../evil.sh ===\nrm -rf\n=== /abs.txt ===\nx\n=== test/a_test.dart ===\n```dart\ntest()\n```"])
        self.assertEqual(sorted(fl), ["lib/main.dart", "test/a_test.dart"]); self.assertEqual(fl["test/a_test.dart"], "test()")
        z = W.build_zip(fl, "# r"); self.assertTrue(W.validate("zip", z))
    def test_sources_only_from_fetch(self):
        calls = []
        def fetch(url):
            calls.append(url)
            if "wikipedia" in url: return {"query": {"search": [{"title": "حي", "snippet": "نص <b>x</b>"}]}}
            return {"message": {"items": [{"title": "A paper", "DOI": "10.1/x", "URL": "https://doi.org/10.1/x", "author": [{"given": "A", "family": "B"}], "issued": {"date-parts": [[2023]]}}]}}
        s = W.gather_sources("حي", "neighborhood", fetch, "2026-12-08")
        self.assertTrue(all(x["verified"] and x["url"].startswith("https://") and x["accessedAt"] == "2026-12-08" for x in s)); self.assertEqual({x["via"] for x in s}, {"wikipedia-ar", "wikipedia-en", "crossref"})
        self.assertEqual(W.gather_sources("حي", "x", lambda u: None), [])  # لا شبكة = لا مصادر (لا اختلاق)
    def test_full_pipeline_novel(self):
        async def go():
            gen = fake_gen_factory(); fetch = lambda u: None
            base = {"agent": AGENT, "agentId": "noor", "workId": "w1_noor", "kind": "novel", "kindAr": "رواية", "exts": ["pdf", "md"], "version": 1, "previous": [], "avoid": [], "lessons": [], "chunksTotal": 3}
            work = {}
            r = await W.run_stage({**base, "stage": "spot", "work": work}, gen, fetch); work["spot"] = r["data"]; self.assertTrue(r["data"]["problem"])
            r = await W.run_stage({**base, "stage": "propose", "work": work}, gen, fetch); work.update(r["data"]); self.assertEqual(work["title"], "حكايات الحي الأخيرة")
            r = await W.run_stage({**base, "stage": "research", "work": work}, gen, fetch); self.assertEqual(r["data"]["sources"], []); self.assertEqual(r["origin"], "server_no_sources"); work["sources"] = r["data"]["sources"]
            r = await W.run_stage({**base, "stage": "plan", "work": work}, gen, fetch); work["plan"] = {"tasks": r["data"]["tasks"]}; self.assertEqual(len(r["data"]["tasks"]), 3)
            content = []
            for i in range(3):
                r = await W.run_stage({**base, "stage": "develop", "chunk": i, "work": work, "content": content}, gen, fetch); content.append(r["data"]["text"])
            r = await W.run_stage({**base, "stage": "review", "work": work, "content": content}, gen, fetch); self.assertGreater(r["data"]["score"], 0.5)
            r = await W.run_stage({**base, "stage": "produce", "work": work, "content": content}, gen, fetch)
            files = r["data"]["files"]; self.assertEqual([f["ext"] for f in files], ["pdf", "md"]); self.assertTrue(all(f["valid"] and f["size"] > 0 for f in files))
            pdf = base64.b64decode(files[0]["b64"]); self.assertTrue(W.validate("pdf", pdf)); open("/tmp/wl_novel.pdf", "wb").write(pdf)
            r2 = await W.run_stage({**base, "stage": "lessons", "work": work}, gen, fetch); self.assertTrue(r2["data"]["lessons"])
        asyncio.run(go())
    def test_painting_and_app_produce(self):
        async def go():
            gen = fake_gen_factory(); a = {**AGENT, "id": "salma", "name": "سلمى طلال"}
            r = await W.produce({"agent": a, "kind": "painting", "kindAr": "لوحة", "workId": "w2", "version": 1, "work": {"title": "ضوء الحي", "description": "د"}, "content": []}, gen)
            self.assertEqual({f["role"] for f in r["files"]}, {"main", "preview", "statement"}); self.assertEqual(r["productState"], "artwork"); self.assertTrue(all(f["valid"] for f in r["files"]))
            r = await W.produce({"agent": {**a, "id": "tariq"}, "kind": "app_project", "kindAr": "تطبيق", "workId": "w3", "version": 1, "work": {"title": "تطبيق", "description": "د"}, "content": ["=== lib/main.dart ===\nvoid main(){}\n=== test/a_test.dart ===\nvoid main(){}"]}, gen)
            self.assertEqual(r["productState"], "code"); self.assertFalse(r["apk"]["built"]); z = zipfile.ZipFile(io.BytesIO(base64.b64decode(r["files"][0]["b64"]))); self.assertIn("lib/main.dart", z.namelist())
            with self.assertRaises(W.StageError): await W.produce({"agent": a, "kind": "app_project", "workId": "w4", "version": 1, "work": {}, "content": ["نص بلا ملفات"]}, gen)
        asyncio.run(go())
    def test_bad_model_output_is_error_not_fabrication(self):
        async def bad(m): return "لا أعرف"
        async def go():
            with self.assertRaises(W.StageError): await W.run_stage({"stage": "propose", "agent": AGENT, "work": {}, "previous": []}, bad)
            with self.assertRaises(W.StageError): await W.run_stage({"stage": "develop", "agent": AGENT, "work": {}, "content": [], "chunk": 0, "chunksTotal": 1}, bad)
        asyncio.run(go())
    def test_dialogue(self):
        async def gen(m): return json.dumps({"lines": [{"who": "a", "text": "صباح الخير يا هادي"}, {"who": "b", "text": "أهلاً نور، كيف حال الرواية؟"}, {"who": "a", "text": "تقدمت فصلاً"}], "learnedA": "هادي يسأل عن الرواية", "learnedB": ""}, ensure_ascii=False)
        async def go():
            r = await W.dialogue({"a": AGENT, "b": {**AGENT, "name": "هادي"}, "turns": 4, "context": {"place": "الشارع"}}, gen); self.assertEqual(len(r["lines"]), 3); self.assertEqual(r["lines"][0]["who"], "a")
            async def bad(m): return "x"
            with self.assertRaises(W.StageError): await W.dialogue({"a": AGENT, "b": AGENT}, bad)
        asyncio.run(go())
    def test_prompts_carry_no_private_data_and_state_rules(self):
        log = []
        async def go(): await W.run_stage({"stage": "spot", "agent": AGENT, "work": {}, "previous": [{"id": "x", "title": "t", "description": "d"}], "kindAr": "رواية"}, fake_gen_factory(log))
        asyncio.run(go()); sys_msg = log[0][0]["content"]
        self.assertIn("لا تخترع مصادر", sys_msg); self.assertIn("حقوق النشر", sys_msg)

if __name__ == "__main__": unittest.main()
