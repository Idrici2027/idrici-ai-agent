"""اختبارات سجل المصادر (مقررات/PDF/Drive/يوتيوب/مؤلفون/اكتشاف) — بلا شبكة حقيقية.

كل الجلب هنا عبر ``http_get``/``http_fetch`` مزيَّفتين، لذا تثبت هذه الاختبارات
المنطق (القوائم المسموحة، التحويلات، PDF، العائلات، اختيار المقاطع، الأخطاء) ولا
تثبت أن أي موقع حقيقي يعمل أو أن مسار صفحة مسجَّل صحيح: ذلك لم يُجرَّب.
"""

import contextlib
import copy
import json
import os
import sys
import urllib.request

import pytest
from app.agent import method_catalog as catalog
from app.agent import method_library as ml
from app.agent import source_discovery as sd
from app.agent import source_registry as sreg
from test_method_library import ABSTRACT, ARTICLE, ScriptedProvider, good_pack, make_http, run

DRIVE_SHARE = "https://drive.google.com/file/d/1AbCdEfGhIjKlMnOp/view?usp=sharing"
BODY_A = ("<html><head><title>x</title><script>alert('pwned')</script></head><body>"
          "<p>The k-means algorithm is an iterative technique. Each iteration assigns every "
          "point to the closest centroid and recomputes each centroid as the mean. " * 3 +
          "</p></body></html>")
TEXT_B = ("Lecture notes: k-means clustering is a method that minimizes the within-cluster "
          "sum of squares. We show that Lloyd's iteration decreases the objective. " * 3)


def reg_data(**extra):
    data = {"sources": [
        {"id": "st-a", "type": "course_notes", "title": "Stanford CS229 notes",
         "url": "https://cs229.stanford.edu/a.html", "family": "stanford",
         "tags": ["ml"], "fetch": "auto"},
        {"id": "st-b", "type": "lecture_slides", "title": "Stanford CS231n slides",
         "url": "https://cs231n.stanford.edu/b.html", "family": "stanford",
         "tags": ["ml"], "fetch": "auto"},
        {"id": "mit-pdf", "type": "pdf", "title": "MIT lecture PDF",
         "url": "https://ocw.mit.edu/lec1.pdf", "family": "mit", "tags": ["ml"], "fetch": "auto"},
        {"id": "dz-drive", "type": "pdf", "title": "مقياس التعلم الآلي", "university": "Milia",
         "url": DRIVE_SHARE, "lang": "fr", "tags": ["ml"], "fetch": "auto"},
        {"id": "book-lo", "type": "textbook", "title": "A closed textbook",
         "url": "https://book.example.org/", "tags": ["ml"], "fetch": "link_only"},
        {"id": "yt-x", "type": "video_ref", "title": "Stanford Online (YouTube)",
         "url": "https://www.youtube.com/@stanfordonline", "tags": ["ml"],
         "fetch": "link_only", "channel_title": "Stanford Online"},
        {"id": "exam-x", "type": "exam_ref", "title": "Old exam", "tags": ["ml"],
         "url": "https://univ.example.dz/exam.pdf", "fetch": "auto"},   # auto مرفوض لـ exam_ref
        {"id": "bad-ip", "type": "pdf", "url": "http://127.0.0.1/x.pdf", "fetch": "auto"},
    ], "people": [{"name": "Stuart Lloyd", "tags": ["ml"]}],
        "discovery": {"arxiv_categories": ["cs.LG", "cs.CV"],
                      "tag_queries": {"ml": "machine learning"}}}
    data.update(extra)
    return data


@contextlib.contextmanager
def registry(data=None):
    reg = sreg.Registry.from_dict(data or reg_data())
    sreg.set_registry(reg)
    try:
        yield reg
    finally:
        sreg.set_registry(None)


def res(url, body, ctype="text/html", status=200):
    return ml.FetchResult(url, ctype, body if isinstance(body, bytes) else body.encode(), status)


def make_fetch(routes, calls=None):
    def fetch(url, timeout, max_bytes, allow):
        if calls is not None:
            calls.append(url)
        r = routes[url]
        if isinstance(r, Exception):
            raise r
        return r
    return fetch


def code_of(fn):
    with pytest.raises(ml.MethodLibraryError) as e:
        fn()
    return e.value.code


# ------------------------------------------------------------ نطاقات وسجل

def test_allowed_and_refused_domains_and_bad_entries():
    with registry() as reg:
        assert reg.host_allowed("https://cs229.stanford.edu/x")
        assert reg.host_allowed("https://sub.cs229.stanford.edu/x")
        assert not reg.host_allowed("https://cs229.stanford.edu.evil.com/x")
        assert not reg.host_allowed("https://evil.example.com/a.html")
        # روابط الكتب link_only والفيديو لا تُدخل نطاقاتها في القائمة المسموحة
        assert "book.example.org" not in reg.allowed_hosts()
        # exam_ref لا يُجلب نصه أبداً، وعنوان IP مرفوض، وكلاهما مسجَّل سببه
        assert reg.entry("exam-x").fetch == "link_only" and reg.entry("bad-ip") is None
        assert any("exam_ref" in p for p in reg.problems) and any("IP" in p for p in reg.problems)

        f = ml.SourceFetcher(http_fetch=make_fetch({"https://cs229.stanford.edu/a.html":
                                                    res("https://cs229.stanford.edu/a.html", BODY_A)}))
        doc = f.query("registry", "st-a")[0]
        assert doc.provider == "course:stanford" and doc.kind == "course_notes"
        assert "alert" not in doc.text and "k-means" in doc.text   # لا يُنفَّذ ولا يُبقى script
        assert code_of(lambda: f.query("registry", "book-lo")) == "link_only"
        assert code_of(lambda: f.query("registry", "nope")) == "not_registered"
        assert ml.provenance_ok(doc.provider, doc.url, "t")
        assert not ml.provenance_ok(doc.provider, "https://evil.example.com/a.html", "t")


def test_redirect_to_disallowed_domain_is_refused():
    url = "https://cs229.stanford.edu/a.html"
    with registry():
        f = ml.SourceFetcher(http_fetch=make_fetch({url: res("https://evil.example.com/p", BODY_A)}))
        assert code_of(lambda: f.query("registry", "st-a")) == "redirect_blocked"
        # المعالج الحقيقي يفحص كل قفزة قبل اتباعها
        h = ml._GuardedRedirect(sreg.get_registry().host_allowed)
        req = urllib.request.Request(url)
        ok = h.redirect_request(req, None, 302, "Found", {}, "https://cs229.stanford.edu/b.html")
        assert ok.full_url.endswith("/b.html")
        for target, code in (("https://evil.example.com/x", "redirect_blocked"),
                             ("http://cs229.stanford.edu/x", "redirect_blocked"),
                             ("https://accounts.google.com/ServiceLogin", "access_denied")):
            assert code_of(lambda t=target: h.redirect_request(req, None, 302, "F", {}, t)) == code


# ------------------------------------------------------------ PDF

def make_text_pdf(lines):
    stream = "BT /F1 10 Tf 12 TL 40 760 Td " + " T* ".join(f"({t}) Tj" for t in lines) + " ET"
    objs = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R "
            "/Resources << /Font << /F1 5 0 R >> >> >>",
            f"<< /Length {len(stream)} >>\nstream\n{stream}\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    out, offs = b"%PDF-1.4\n", []
    for i, o in enumerate(objs, 1):
        offs.append(len(out))
        out += f"{i} 0 obj\n{o}\nendobj\n".encode()
    xref = len(out)
    out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode()
    out += "".join(f"{o:010d} 00000 n \n" for o in offs).encode()
    return out + f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF".encode()


def test_pdf_text_scanned_and_missing_library():
    url = "https://ocw.mit.edu/lec1.pdf"
    pdf = res(url, b"%PDF-1.4 fake", "application/pdf")
    with registry():
        good = ml.SourceFetcher(http_fetch=make_fetch({url: pdf}),
                                pdf_text=lambda b: (TEXT_B, 3))
        d = good.query("registry", "mit-pdf")[0]
        assert d.provider == "course:mit" and "k-means" in d.text and d.kind == "pdf"
        scanned = ml.SourceFetcher(http_fetch=make_fetch({url: pdf}), pdf_text=lambda b: ("", 12))
        with pytest.raises(ml.MethodLibraryError) as e:
            scanned.query("registry", "mit-pdf")
        assert e.value.code == "unreadable" and "غير قابل للقراءة" in str(e.value)
        # غياب المكتبة الاختيارية: خطأ صريح لا فشل صامت
        saved = sys.modules.get("pypdf")
        sys.modules["pypdf"] = None
        try:
            nolib = ml.SourceFetcher(http_fetch=make_fetch({url: pdf}))
            assert code_of(lambda: nolib.query("registry", "mit-pdf")) == "pdf_unsupported"
        finally:
            sys.modules.pop("pypdf", None)
            if saved is not None:
                sys.modules["pypdf"] = saved
    # مع pypdf الحقيقي (إن وُجد): PDF نصي مقروء وPDF بلا نص يُصنَّف ممسوحاً
    pytest.importorskip("pypdf")
    from pypdf import PdfWriter
    lines = [f"Lecture {i}: k-means clustering partitions observations into k clusters" for i in range(6)]
    assert "k-means" in ml.pdf_to_text(make_text_pdf(lines))
    import io
    blank = io.BytesIO()
    w = PdfWriter()
    w.add_blank_page(612, 792)
    w.write(blank)
    assert code_of(lambda: ml.pdf_to_text(blank.getvalue())) == "unreadable"


# ------------------------------------------------------------ بحث كامل: فشل مصدر، عائلات، مراجعة فقط

def test_failing_source_does_not_fail_research_and_refs_are_review_only():
    login = "https://accounts.google.com/ServiceLogin?continue=x"
    drive_url = "https://drive.google.com/uc?export=download&id=1AbCdEfGhIjKlMnOp"
    calls = []
    routes = {
        "https://cs229.stanford.edu/a.html": ml.MethodLibraryError("source_http", "HTTP 500"),
        "https://cs231n.stanford.edu/b.html": res("https://cs231n.stanford.edu/b.html", BODY_A),
        "https://ocw.mit.edu/lec1.pdf": res("https://ocw.mit.edu/lec1.pdf", b"%PDF-1.4", "application/pdf"),
        drive_url: res(login, "<html>sign in</html>"),
    }
    with registry():
        fetcher = ml.SourceFetcher(make_http(), http_fetch=make_fetch(routes, calls),
                                   pdf_text=lambda b: (TEXT_B, 2))
        out = run(ml.research_method(
            "K-means", fetcher=fetcher, provider=ScriptedProvider(good_pack(("S1", "S2", "S3"))),
            options=ml.ResearchOptions(use_registry=True)))
    assert out["status"] in ("ready", "learned")
    errs = out["verification"]["provider_errors"]
    assert "HTTP 500" in errs["registry:st-a"]
    assert errs["registry:dz-drive"].startswith("access_denied")       # Drive: فشل صريح
    assert calls.count(drive_url) == 1                                  # بلا محاولة التفافية
    fams = {s["family"] for s in out["sources"]}
    assert {"course:stanford", "course:mit"} <= fams
    assert {s["kind"] for s in out["sources"] if s["family"].startswith("course")} == {
        "lecture_slides", "pdf"}
    # الفيديو والامتحان والكتاب link_only: للمراجعة فقط، لم يُجلب منها شيء ولا تظهر مصادر
    review = {r["entry_id"]: r for r in out["review_refs"]}
    assert {"yt-x", "exam-x", "book-lo"} <= set(review)
    assert all(not r["verified"] and r["role"] == "review_only" for r in review.values())
    assert not any(u for u in calls if "youtube" in u or "exam" in u or "book.example" in u)
    assert not {s.get("entry_id") for s in out["sources"]} & set(review)


def test_family_independence_follows_registry_families():
    with registry() as reg:
        def doc(entry_id, text):
            e = reg.entry(entry_id)
            return ml.SourceDoc(e.provider, e.title, e.url, text, "2026-01-01T00:00:00Z",
                                kind=e.kind, lang=e.lang, entry_id=e.id)
        a, b, c = doc("st-a", BODY_A), doc("st-b", TEXT_B), doc("mit-pdf", ARTICLE)
        paper = ml.SourceDoc("arxiv", "On k-means", "http://arxiv.org/abs/1234.5678", ABSTRACT, "t")
        two_same = ml.assess_sources(["k-means"], [a, b])
        assert two_same.families == ["course:stanford"] and two_same.level == "single"
        mixed = ml.assess_sources(["k-means"], [doc("st-a", BODY_A), paper])
        assert mixed.families == ["arxiv", "course:stanford"] and mixed.level == "strong"
        other_univ = ml.assess_sources(["k-means"], [doc("st-a", BODY_A), doc("mit-pdf", TEXT_B)])
        assert other_univ.level == "strong"
        assert len({ml.provider_family(x) for x in (a.provider, c.provider, paper.provider)}) == 3
        assert 0.3 < ml.provider_trust(a.provider) <= 1.0


# ------------------------------------------------------------ اختيار المقاطع

def test_chunk_selection_diverse_under_configurable_cap():
    filler = "Unrelated paragraph about optimization and data. " * 40
    mention = "Here k-means clustering is explained: it alternates assignment and update steps. "
    long1 = (filler * 10)[:20000] + mention + filler * 5
    long2 = (filler * 8)[:15000] + mention.replace("explained", "defined") + filler * 5
    short = "Short note on k-means clustering and centroids. " * 60          # ~2900 حرف
    docs = [ml.SourceDoc("course:stanford", "A", "u1", long1, "t"),
            ml.SourceDoc("course:mit", "B", "u2", short, "t"),
            ml.SourceDoc("course:cmu", "C", "u3", long2, "t")]
    chunks = ml.select_source_chunks(docs, ["k-means"], total_chars=9000)
    assert sum(map(len, chunks)) <= 9000 and all(chunks)
    assert "k-means" in chunks[0] and "k-means" in chunks[2]   # ذكر عميق بعد 6000 حرف يُلتقط
    assert chunks[1] == short                                  # ما يتسع يؤخذ كاملاً
    assert sum(map(len, ml.select_source_chunks(docs, ["k-means"], total_chars=4000))) <= 4000
    # الصلة تُقاس على المقاطع لا على أول 6000 حرف فقط
    deep = ml.SourceDoc("course:stanford", "Notes", "u", long1, "t")
    assert ml.relevance_of(["k-means"], deep)[0] > 0
    o = ml.ResearchOptions()
    assert o.total_source_chars == 18000 == ml.MAX_TOTAL_SOURCE_CHARS and not o.use_registry


# ------------------------------------------------------------ Drive

def test_drive_links_converted_and_access_denied_without_bypass():
    assert sreg.drive_export_url(DRIVE_SHARE) == (
        "https://drive.google.com/uc?export=download&id=1AbCdEfGhIjKlMnOp")
    assert sreg.drive_export_url("https://docs.google.com/document/d/1AbCdEfGhIjKlMnOp/edit") == (
        "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOp/export?format=txt")
    assert sreg.drive_export_url("https://example.com/file/d/1AbCdEfGhIjKlMnOp") is None
    target = "https://drive.google.com/uc?export=download&id=1AbCdEfGhIjKlMnOp"
    cases = {
        "login_redirect": res("https://accounts.google.com/ServiceLogin", "x"),
        "login_page": res(target, "<html>Sign in - Google Accounts accounts.google.com</html>"),
        "http_403": ml.MethodLibraryError("access_denied", "HTTP 403"),
        "http_404": ml.MethodLibraryError("source_http", "HTTP 404"),
    }
    with registry() as reg:
        assert "drive.usercontent.google.com" in reg.allowed_hosts()
        for name, r in cases.items():
            calls = []
            f = ml.SourceFetcher(http_fetch=make_fetch({target: r}, calls))
            assert code_of(lambda: f.query("registry", "dz-drive")) == "access_denied", name
            assert calls == [target]                       # طلب واحد فقط
    with registry({"sources": [reg_data()["sources"][0]]}) as reg:
        assert "drive.google.com" not in reg.allowed_hosts()   # Drive لا يُسمح به بلا مدخل Drive


# ------------------------------------------------------------ يوتيوب وترجمات المستخدم

def test_youtube_without_key_and_with_key_and_user_transcript(tmp_path):
    def boom(url, timeout):
        raise AssertionError("لا طلب شبكة بلا مفتاح")
    saved = os.environ.pop("YOUTUBE_API_KEY", None)
    try:
        with registry():
            assert ml.SourceFetcher(boom).query("youtube", "k-means") == []
            os.environ["YOUTUBE_API_KEY"] = "SECRET-KEY-123"
            feed = json.dumps({"items": [
                {"id": {"videoId": "abcdefghijk"}, "snippet": {
                    "title": "k-means clustering lecture", "description": "Lloyd's k-means",
                    "channelTitle": "Stanford Online", "publishedAt": "2024-05-01T00:00:00Z"}},
                {"id": {"videoId": "zzzzzzzzzzz"}, "snippet": {
                    "title": "k-means by a random channel", "description": "", "channelTitle": "Random"}},
            ]})
            seen = []
            docs = ml.SourceFetcher(lambda u, t: (seen.append(u), feed)[1]).query("youtube", "k-means")
            assert [d.entry_id for d in docs] == ["yt-x"] and docs[0].kind == "video_ref"
            a = ml.assess_sources(["k-means"], docs)
            assert not a.text_docs and a.review_docs == docs        # ذكر عرضي لا مصدر مُتحقَّق
            assert a.summary()["sources"][0]["verified"] is False
            # لا يتسرب المفتاح إلى سجل الأخطاء
            def denied(url, timeout):
                raise ml.MethodLibraryError("source_http", "HTTP 403")
            kind, _, err = ml._do_query(ml.SourceFetcher(denied), ml.Query("youtube", "x"), [])
            assert "SECRET-KEY-123" not in err
    finally:
        os.environ.pop("YOUTUBE_API_KEY", None)
        if saved is not None:
            os.environ["YOUTUBE_API_KEY"] = saved
    # ترجمة نصية يوفرها المستخدم: مصدر نصي مرتبط برابط الفيديو، بثقة محدودة
    (tmp_path / "lec1.srt").write_text(
        "1\n00:00:01,000 --> 00:00:05,000\n" + ("k-means clustering is a method that groups data. " * 8),
        encoding="utf-8")
    data = {"transcripts_dir": "", "sources": [
        {"id": "yt-lec", "type": "video_ref", "title": "Lecture 1", "weight": 0.9,
         "url": "https://www.youtube.com/watch?v=abcdefghijk", "family": "yt:lec", "tags": ["ml"],
         "fetch": "link_only", "transcript_file": "lec1.srt"}]}
    os.environ["IDRICI_TRANSCRIPTS_DIR"] = str(tmp_path)
    try:
        with registry(data) as reg:
            e = reg.entry("yt-lec")
            doc = ml.SourceFetcher().query("registry", "yt-lec")[0]
            assert doc.kind == "transcript" and "-->" not in doc.text and "k-means" in doc.text
            assert doc.provider == "transcript:yt:lec" and ml.provenance_ok(doc.provider, doc.url, "t")
            assert e.weight <= sreg.TRANSCRIPT_MAX_TRUST and reg.review_entries({"ml"}) == []
    finally:
        os.environ.pop("IDRICI_TRANSCRIPTS_DIR", None)


# ------------------------------------------------------------ المؤلف + الموضوع

def test_author_queries_use_author_with_topic_and_verify_authorship():
    urls = []
    feed = ("<feed xmlns='http://www.w3.org/2005/Atom'>"
            "<entry><id>http://arxiv.org/abs/1111.1111</id><title>K-means by Lloyd</title>"
            f"<summary>{ABSTRACT}</summary><published>2012-01-01T00:00:00Z</published>"
            "<author><name>Stuart Lloyd</name></author></entry>"
            "<entry><id>http://arxiv.org/abs/2222.2222</id><title>Other</title>"
            f"<summary>{ABSTRACT}</summary><author><name>Someone Else</name></author></entry></feed>")

    def http(url, timeout):
        urls.append(url)
        if "arxiv.org" in url:
            return feed
        if "/authors?" in url:
            return json.dumps({"results": [
                {"id": "https://openalex.org/A1", "display_name": "Stuart Lloyd", "cited_by_count": 10},
                {"id": "https://openalex.org/A2", "display_name": "Stuart Lloyd", "cited_by_count": 900},
                {"id": "https://openalex.org/A3", "display_name": "Stuart Lloyds", "cited_by_count": 5000}]})
        return json.dumps({"results": [
            {"id": "https://openalex.org/W1", "title": "Least squares quantization", "doi": None,
             "publication_year": 1982, "abstract_inverted_index": {"k-means": [0]},
             "authorships": [{"author": {"id": "https://openalex.org/A2"}}]},
            {"id": "https://openalex.org/W2", "title": "Not his", "authorships": [
                {"author": {"id": "https://openalex.org/A9"}}]}]})
    f = ml.SourceFetcher(http)
    docs = f.query("arxiv_author", "k-means", author="Stuart Lloyd")
    assert [d.title for d in docs] == ["K-means by Lloyd"] and docs[0].provider == "arxiv"
    assert "au%3A%22Stuart+Lloyd%22" in urls[0] and "all%3A%22k-means%22" in urls[0]
    oa = f.query("openalex_author", "k-means", author="Stuart Lloyd")
    assert [d.title for d in oa] == ["Least squares quantization"] and oa[0].provider == "openalex"
    assert "authorships.author.id%3AA2" in urls[-1]          # أعلى استشهاداً بتطابق اسم تام


# ------------------------------------------------------------ الاكتشاف والأسماء الجديدة

def make_discovery_http(fail_openalex=False, offline=False):
    def http(url, timeout):
        if offline:
            raise ml.OfflineError("down")
        if "arxiv.org" in url:
            return ("<feed xmlns='http://www.w3.org/2005/Atom'>"
                    "<entry><id>http://arxiv.org/abs/2601.00001</id><title>Agentic Tree Search</title>"
                    "<summary>s</summary><published>2026-10-01T00:00:00Z</published>"
                    "<author><name>Ada Newcomer</name></author></entry>"
                    "<entry><id>http://arxiv.org/abs/1501.00001</id><title>Ancient paper</title>"
                    "<summary>s</summary><published>2015-01-01T00:00:00Z</published>"
                    "<author><name>Old Timer</name></author></entry></feed>")
        if fail_openalex:
            raise ml.MethodLibraryError("source_http", "HTTP 500")
        return json.dumps({"results": [
            {"id": "https://openalex.org/W5", "title": "Agentic Tree Search", "doi": None,
             "publication_date": "2026-09-01", "cited_by_count": 700,
             "authorships": [{"author": {"display_name": "Ada Newcomer"}},
                             {"author": {"display_name": "Stuart Lloyd"}}]},
            {"id": "https://openalex.org/W6", "title": "Sparse Mixture Routing", "doi": "10.1/x",
             "publication_date": "2026-08-01", "cited_by_count": 900,
             "authorships": [{"author": {"display_name": "Ada Newcomer"}}]}]})
    return http


def test_discovery_returns_candidates_for_review_and_writes_nothing():
    ncat, nsrc = len(catalog.CATALOG), 0
    with registry() as reg:
        nsrc = len(reg.entries)
        out = sd.discover_candidates(ml.SourceFetcher(make_discovery_http()), tags=["ml"],
                                     sleep=lambda s: None, registry=reg)
        titles = [m["title"] for m in out["methods"]]
        assert titles.count("Agentic Tree Search") == 1 and "Ancient paper" not in titles
        assert out["review_required"] and all(m["status"] == "candidate" for m in out["methods"])
        names = [p["name"] for p in out["people"]]
        assert names == ["Ada Newcomer"]                        # المسجَّل (Lloyd) مستثنى
        assert out["people"][0]["status"] == "unverified_candidate"
        partial = sd.discover_candidates(ml.SourceFetcher(make_discovery_http(fail_openalex=True)),
                                         tags=["ml"], sleep=lambda s: None, registry=reg)
        assert "openalex:ml" in partial["provider_errors"] and partial["methods"]
        with pytest.raises(ml.OfflineError):
            sd.discover_candidates(ml.SourceFetcher(make_discovery_http(offline=True)),
                                   tags=["ml"], sleep=lambda s: None, registry=reg)
        assert len(reg.entries) == nsrc and len(catalog.CATALOG) == ncat   # لا شيء دخل تلقائياً


def test_catalog_extension_needs_approval_and_feeds_recognition(tmp_path):
    saved = copy.deepcopy(catalog.CATALOG)
    path = tmp_path / "ext.json"
    path.write_text(json.dumps({"aliases": [
        {"id": "kmeans", "synonyms": ["Approved Alias Method"], "approved": True},
        {"id": "kmeans", "synonyms": ["Pending Alias Name"]}]}), encoding="utf-8")
    try:
        assert catalog.apply_extensions(path) == []
        syn = catalog.entries_by_id()["kmeans"]["synonyms"]
        assert "Approved Alias Method" in syn and "Pending Alias Name" not in syn
        assert "Approved Alias Method" in ml.build_profile("k-means").texts   # يصل لمحرك التعرف
        path.write_text(json.dumps({"aliases": [{"id": "ghost", "approved": True}]}), encoding="utf-8")
        assert catalog.apply_extensions(path)                    # عيب مسجَّل لا استثناء
        path.write_text("{ not json", encoding="utf-8")
        assert catalog.apply_extensions(path)
    finally:
        catalog.CATALOG[:] = saved
