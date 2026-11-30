"""اختبارات محرك التعرف الذكي على الأساليب (S01) — بلا شبكة حقيقية.

الشبكة تُحاكى بـ ``Web`` (تعيد استجابات بصيغ الواجهات الحقيقية)، والنموذج
بمزوّد مبرمج. النتيجة تثبت منطق المحرك فقط؛ لم تُجرَّب الشبكة الحقيقية.
"""
import asyncio
import json
from datetime import datetime, timedelta, timezone
from urllib.parse import parse_qs, urlparse

import pytest
from app.agent import method_library as ml
from test_method_library import ScriptedProvider, good_pack


def run(coro):
    return asyncio.run(coro)


def article(name, extra="", n=3):
    return (f"{name} is a method used in data analysis. The {name} algorithm "
            f"works iteratively and the {name} procedure is widely studied. "
            + extra) * n


class Web:
    """شبكة مزيّفة. كل مدخل: (when=[أجزاء استعلام], title, text)."""

    def __init__(self, wiki=(), wiki_ar=(), arxiv=(), openalex=(), crossref=(),
                 suggest=None, langlinks=None, offline=False, fail_all_http=None):
        self.wiki, self.wiki_ar = list(wiki), list(wiki_ar)
        self.arxiv, self.openalex, self.crossref = list(arxiv), list(openalex), list(crossref)
        self.suggest, self.langlinks = suggest or {}, langlinks or {}
        self.offline, self.fail_all_http = offline, fail_all_http
        self.calls = []

    @staticmethod
    def hit(when, q):
        k = ml.fold_key(q)
        return any(ml.fold_key(w) in k for w in when)

    def __call__(self, url, timeout):
        self.calls.append(url)
        if self.offline:
            raise ml.OfflineError("down")
        if self.fail_all_http:
            raise ml.MethodLibraryError("source_http", f"HTTP {self.fail_all_http}")
        u = urlparse(url)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if "wikipedia.org" in u.netloc:
            pool = self.wiki_ar if u.netloc.startswith("ar.") else self.wiki
            lang = u.netloc.split(".")[0]
            if q.get("prop") == "langlinks":
                t = self.langlinks.get((lang, q["titles"]))
                pages = {"1": {"langlinks": [{"lang": q["lllang"], "*": t}]}} if t else {"1": {}}
                return json.dumps({"query": {"pages": pages}})
            if q.get("list") == "search":
                if q.get("srinfo") == "suggestion":
                    s = self.suggest.get(q["srsearch"])
                    return json.dumps({"query": {"search": [], "searchinfo": (
                        {"suggestion": s} if s else {})}})
                hits = [{"title": t, "snippet": ""} for w, t, _ in pool if self.hit(w, q["srsearch"])]
                return json.dumps({"query": {"search": hits}})
            for _, t, text in pool:
                if t == q.get("titles"):
                    return json.dumps({"query": {"pages": {"1": {"title": t, "extract": text}}}})
            return json.dumps({"query": {"pages": {}}})
        if "arxiv.org" in u.netloc:
            ents = "".join(
                f"<entry><id>{i}</id><title>{t}</title><summary>{s}</summary>"
                "<published>2015-03-01T00:00:00Z</published></entry>"
                for w, t, s, i in self.arxiv if self.hit(w, q["search_query"]))
            return f"<feed xmlns='http://www.w3.org/2005/Atom'>{ents}</feed>"
        if "openalex.org" in u.netloc:
            res = []
            for w, t, s, doi in self.openalex:
                if self.hit(w, q["search"]):
                    inv = {}
                    for i, word in enumerate(s.split()):
                        inv.setdefault(word, []).append(i)
                    res.append({"id": "https://openalex.org/W1", "doi": f"https://doi.org/{doi}",
                                "title": t, "publication_year": 2010,
                                "abstract_inverted_index": inv,
                                "primary_location": {"source": {"display_name": "J. Test"}},
                                "cited_by_count": 5})
            return json.dumps({"results": res})
        if "crossref.org" in u.netloc:
            items = [{"DOI": d, "title": [t], "issued": {"date-parts": [[2001]]},
                      "URL": f"https://doi.org/{d}"}
                     for w, t, d in self.crossref if self.hit(w, q["query.bibliographic"])]
            return json.dumps({"message": {"items": items}})
        raise AssertionError(url)

    def count(self, host):
        return sum(1 for c in self.calls if host in c)


def go(name, web, provider=None, **kw):
    p = provider or ScriptedProvider(good_pack(("S1", "S2")))
    out = run(ml.research_method(name, fetcher=ml.SourceFetcher(web), provider=p, **kw))
    return out, p


def kmeans_web():
    t = "k-means clustering"
    return Web(
        wiki=[(["kmeans", "k means"], "K-means clustering", article("k-means clustering"))],
        arxiv=[(["kmeans", "k means"], "On k-means convergence", article("k-means"),
                "http://arxiv.org/abs/1234.5678v2")],
        crossref=[(["kmeans"], "Least squares quantization (k-means)", "10.1000/x1")],
        langlinks={("en", "K-means clustering"): "خوارزمية كي-مينز"})


def pca_web():
    return Web(
        wiki=[(["principal component"], "Principal component analysis",
               article("principal component analysis"))],
        openalex=[(["principal component"], "Principal component analysis: a review",
                   article("principal component analysis (PCA)"), "10.1000/pca")])


# ---------------------------------------------------------------- الأسماء

def test_fold_vectors_shared_with_dart():
    from pathlib import Path
    f = Path(__file__).resolve().parents[2] / "docs" / "S01_name_fold_vectors.json"
    cases = json.loads(f.read_text(encoding="utf-8"))["cases"]
    for raw, want in cases.items():
        assert ml.fold_key(raw) == want, raw
    assert ml.core_key("k-means algorithm") == "kmeans"


def test_variants_cover_required_kinds():
    p = ml.build_profile("principal component analysis")
    kinds = {f.kind for f in p.forms}
    assert {"original", "abbreviation", "synonym", "translation_ar"} <= kinds
    texts = [f.text for f in p.forms]
    assert "PCA" in texts and "تحليل المكونات الرئيسية" in texts
    k = ml.build_profile("kmeans")
    assert "Lloyd's algorithm" in [f.text for f in k.forms]
    assert any(a["name"] == "Stuart Lloyd" and not a["confirmed"] for a in k.authors)


# ---------------------------------------------------------------- النجاح بأشكال الاسم

def test_full_academic_name():
    out, _ = go("principal component analysis", pca_web())
    assert out["status"] in ("ready", "learned") and out["pack"]
    rec = out["recognition"]
    assert rec["canonical_name"] == "principal component analysis"
    assert rec["checks"]["name_linked"] and rec["confidence"] >= 0.55
    assert out["verification"]["level"] == "strong"


def test_short_name_abbreviation():
    out, _ = go("PCA", pca_web())
    assert out["status"] in ("ready", "learned")
    assert out["recognition"]["canonical_name"] == "principal component analysis"
    assert any(a["text"] == "PCA" for a in out["recognition"]["aliases"])


def test_arabic_name_with_different_english_name():
    web = Web(wiki=[(["random forest"], "Random forest", article("random forest"))],
              openalex=[(["random forest"], "Random forests", article("random forest"), "10.1000/rf")])
    out, _ = go("الغابات العشوائية", web)
    assert out["status"] in ("ready", "learned")
    assert out["recognition"]["canonical_name"] == "random forest"
    assert any(a["text"] == "الغابات العشوائية" for a in out["recognition"]["aliases"])


def test_arabic_unknown_name_uses_wikipedia_langlinks():
    web = Web(wiki_ar=[(["دلفي"], "طريقة دلفي", article("طريقة دلفي"))],
              wiki=[(["delphi"], "Delphi method", article("Delphi method"))],
              langlinks={("ar", "طريقة دلفي"): "Delphi method"})
    out, _ = go("اسلوب التنبؤ دلفي", web)
    assert out["status"] in ("ready", "learned")
    rec = out["recognition"]
    # الترجمة الإنجليزية جاءت من روابط اللغات (استرداد) لا من تخمين
    assert any(f["text"] == "Delphi method" and f["origin"] == "wikipedia_langlinks"
               for f in rec["aliases"])
    assert {s["provider"] for s in out["sources"]} == {"wikipedia_ar", "wikipedia"}
    assert out["verification"]["level"] == "single"   # عائلة ويكيبيديا تُحسب مرة واحدة


def test_simple_typo():
    out, _ = go("kmeens", kmeans_web())
    assert out["status"] in ("ready", "learned")
    assert out["recognition"]["canonical_name"] == "k-means clustering"
    assert out["recognition"]["input_name"] == "kmeens"


def test_typo_not_in_catalog_uses_wikipedia_suggestion():
    web = Web(wiki=[(["isolation forest"], "Isolation forest", article("isolation forest"))],
              suggest={"isolation forrest": "isolation forest"})
    out, _ = go("isolation forrest", web)
    assert out["status"] == "learned"
    assert out["recognition"]["strategy"] == "spelling"
    assert any(a["kind"] == "spelling" and a["origin"] == "wikipedia_suggestion"
               for a in out["recognition"]["aliases"])


def test_multiple_names_stored_and_authors_only_if_confirmed():
    web = kmeans_web()
    web.wiki[0] = (web.wiki[0][0], web.wiki[0][1],
                   article("k-means clustering", "Stuart Lloyd proposed it. Also known as Lloyd's algorithm."))
    out, _ = go("k-means", web)
    rec = out["recognition"]
    texts = {a["text"] for a in rec["aliases"]}
    assert {"k-means", "Lloyd's algorithm", "k-means clustering"} <= texts
    assert [a["name"] for a in rec["authors"]] == ["Stuart Lloyd"]   # MacQueen لم يرد في مصدر
    assert any(a["kind"] == "translation_ar" for a in rec["aliases"])


# ---------------------------------------------------------------- الالتباس

def ambiguous_web():
    return Web(
        wiki=[(["linear discriminant"], "Linear discriminant analysis",
               article("linear discriminant analysis (LDA)")),
              (["latent dirichlet"], "Latent Dirichlet allocation",
               article("latent Dirichlet allocation (LDA)"))],
        openalex=[(["linear discriminant"], "Linear discriminant analysis revisited",
                   article("linear discriminant analysis"), "10.1000/lda")])


def test_two_similar_names_ask_user_without_searching():
    web = ambiguous_web()
    out, p = go("LDA", web)
    assert out["status"] == "needs_clarification" and out["pack"] is None
    assert {c["id"] for c in out["candidates"]} == {"lda_linear", "lda_latent"}
    assert web.calls == [] and p.calls == []


def test_clarification_resolves_and_excludes_other_meaning():
    web = ambiguous_web()
    out, _ = go("LDA", web, clarification={"candidate_id": "lda_linear"})
    assert out["status"] in ("ready", "learned")
    assert out["recognition"]["canonical_name"] == "linear discriminant analysis"
    titles = {s["title"] for s in out["sources"]}
    assert "Latent Dirichlet allocation" not in titles
    out2, _ = go("LDA", ambiguous_web(), clarification={"hint": "topic model for text"})
    assert out2["recognition"]["canonical_name"] == "latent Dirichlet allocation"


def test_dominant_meaning_is_assumed_and_alternatives_recorded():
    web = Web(wiki=[(["convolutional neural"], "Convolutional neural network",
                     article("convolutional neural network (CNN)"))],
              openalex=[(["convolutional neural"], "Deep CNN review",
                         article("convolutional neural network"), "10.1000/cnn")])
    out, _ = go("CNN", web)
    rec = out["recognition"]
    assert rec["assumed_meaning"] and rec["canonical_name"] == "convolutional neural network"
    assert {a["id"] for a in rec["alternatives"]} == {"cnn_condensed", "cnn_cellular"}


def test_evidence_based_ambiguity_for_unknown_abbreviation():
    web = Web(wiki=[(["abc"], "ABC (bees)", article("Artificial Bee Colony (ABC)")),
                    (["abc"], "ABC (bayes)", article("Approximate Bayesian Computation (ABC)"))])
    out, p = go("ABC", web)
    assert out["status"] == "needs_clarification"
    labels = {c["label"] for c in out["candidates"]}
    assert "Artificial Bee Colony" in labels and "Approximate Bayesian Computation" in labels
    assert p.calls == []


# ---------------------------------------------------------------- فشل وإعادة استراتيجية

def test_no_reliable_sources_fails_without_pack_or_model():
    out, p = go("Zorblax smoothing", Web())
    assert out["status"] == "failed" and out["error"] == "no_sources"
    assert out["pack"] is None and out["recognition"] is None and p.calls == []
    assert out["failure"]["attempts"] and out["searches"] <= 18


def test_first_strategy_fails_then_alternative_succeeds():
    web = Web(wiki=[(["isolation forest"], "Isolation forest", article("isolation forest"))],
              suggest={"isolation forrest": "isolation forest"})
    out, _ = go("isolation forrest", web)
    strategies = [a["strategy"] for a in out["attempts"]]
    assert strategies[0] == "exact_name" and "spelling" in strategies
    assert out["attempts"][0]["outcome"] in ("no_results", "weak")
    assert out["status"] == "learned"


def test_failure_memory_prevents_identical_retry():
    web = Web()
    out, _ = go("Zorblax smoothing", web)
    n1 = len(web.calls)
    hist = [out["failure"]]
    web2 = Web()
    out2, _ = go("Zorblax smoothing", web2, history=hist)
    assert out2["status"] == "failed" and out2["error"] == "strategies_exhausted"
    assert web2.calls == [] and n1 > 0


def test_old_failures_and_new_clarification_justify_retry():
    out, _ = go("Zorblax smoothing", Web())
    old = json.loads(json.dumps(out["failure"]))
    past = (datetime.now(timezone.utc) - timedelta(days=30)).strftime("%Y-%m-%dT%H:%M:%SZ")
    for a in old["attempts"]:
        a["at"] = past
    web = Web()
    go("Zorblax smoothing", web, history=[old])
    assert len(web.calls) > 0


def test_transient_failures_are_retried():
    web = Web(fail_all_http=503)
    out, _ = go("Zorblax smoothing", web)
    assert out["status"] == "failed"
    web2 = Web()
    go("Zorblax smoothing", web2, history=[out["failure"]])
    assert len(web2.calls) > 0


def test_offline_is_not_a_failure():
    with pytest.raises(ml.OfflineError):
        go("Zorblax smoothing", Web(offline=True))


def test_search_is_bounded():
    web = Web()
    out, _ = go("Zorblax smoothing", web, options=ml.ResearchOptions(max_provider_calls=5))
    assert out["searches"] <= 5 and len(web.calls) <= 5
    ticks = iter(range(0, 10000, 30))
    web2 = Web()
    out2, _ = go("Zorblax smoothing", web2,
                 options=ml.ResearchOptions(clock=lambda: next(ticks), wall_seconds=40))
    assert out2["status"] == "failed" and len(web2.calls) <= 18


# ---------------------------------------------------------------- إعادة الاستخدام

def test_reentering_known_method_does_not_search_again():
    out, _ = go("k-means", kmeans_web())
    rec = out["recognition"]
    for entry in ("k-means", "kmeans", "Lloyd's algorithm", "KMeans"):
        web, p = kmeans_web(), ScriptedProvider("{}")
        again = run(ml.research_method(entry, fetcher=ml.SourceFetcher(web), provider=p,
                                       known=rec, have_pack=True))
        assert again["status"] == "cached" and again["searches"] == 0, entry
        assert web.calls == [] and p.calls == []


def test_refresh_uses_only_winning_queries():
    out, _ = go("k-means", kmeans_web())
    rec = out["recognition"]
    web = kmeans_web()
    full_calls = len(go("k-means", kmeans_web())[0] and kmeans_web().calls)
    again, _ = go("k-means", web, known=rec, have_pack=True, refresh=True)
    assert again["status"] in ("ready", "learned")
    assert again["attempts"][0]["strategy"] == "refresh_known"
    assert web.count("wikipedia.org") <= 4 + 2 + 1 and again["searches"] <= 8


def test_stale_or_tampered_known_record_is_not_trusted():
    out, _ = go("k-means", kmeans_web())
    rec = json.loads(json.dumps(out["recognition"]))
    rec["trusted_sources"][0]["url"] = "https://evil.example/x"
    web = kmeans_web()
    again, _ = go("k-means", web, known=rec, have_pack=True)
    assert again["status"] != "cached" and len(web.calls) > 0
    rec2 = json.loads(json.dumps(out["recognition"]))
    rec2["confidence"] = 0.99
    rec2["canonical_name"] = "something else"
    assert not ml.validate_known(rec2, datetime.now(timezone.utc)).valid
    old = datetime.now(timezone.utc) + timedelta(days=200)
    kc = ml.validate_known(out["recognition"], old)
    assert kc.valid and kc.stale and not kc.cacheable


# ---------------------------------------------------------------- جودة المصادر

def test_good_source_with_different_title_is_accepted():
    web = Web(wiki=[(["kmeans"], "Lloyd's algorithm", article("k-means clustering"))])
    out, _ = go("k-means", web, provider=ScriptedProvider(good_pack()))
    assert out["status"] == "learned"
    assert out["sources"][0]["title"] == "Lloyd's algorithm"


def test_explaining_vs_incidental_mention_and_duplicates():
    explain = ml.SourceDoc("wikipedia", "Foo clustering", "https://en.wikipedia.org/wiki/Foo",
                           article("foo clustering"), "t")
    passing = ml.SourceDoc("arxiv", "Paper on traffic", "http://arxiv.org/abs/1",
                           ("Traffic flows are studied over many roads and cities. " * 30)
                           + " We also compared with foo clustering once.", "t")
    other = "We propose a convergence analysis of foo clustering on large graphs. " * 6
    dup = ml.SourceDoc("arxiv", "Convergence of foo clustering", "http://arxiv.org/abs/9v1", other, "t")
    dup2 = ml.SourceDoc("arxiv", "Convergence of foo clustering (v2)", "http://arxiv.org/pdf/9v2", other, "t")
    a = ml.assess_sources(["foo clustering"], [explain, passing, dup, dup2])
    roles = {d.title: d.role for d in a.text_docs + a.mention_docs}
    assert roles["Paper on traffic"] == "mentions"
    assert len(a.text_docs) == 2 and len(a.duplicates) == 1
    assert a.level == "strong"
    assert ml.canonical_url("http://arxiv.org/abs/9v1") == ml.canonical_url("https://arxiv.org/pdf/9v2.pdf")


def test_fabricated_or_weak_sources_rejected():
    fake = ml.SourceDoc("wikipedia", "K-means", "https://made-up.example/k", article("k-means"), "t")
    nodate = ml.SourceDoc("arxiv", "K-means", "http://arxiv.org/abs/2", article("k-means"), "")
    short = ml.SourceDoc("wikipedia", "K-means", "https://en.wikipedia.org/wiki/K", "k-means", "t")
    a = ml.assess_sources(["k-means"], [fake, nodate, short])
    assert a.text_docs == [] and a.level == "none"
    assert not ml.provenance_ok("wikipedia", "https://made-up.example/k")


def test_invented_citations_and_ungrounded_sections_never_build_pack():
    web = kmeans_web()
    out, _ = go("k-means", web, provider=ScriptedProvider(good_pack(("S7",))))
    assert out["status"] == "failed" and out["error"] == "unverifiable" and out["pack"] is None
    long_fake = " ".join(w * 2 for w in ("zebra quantum walrus ostrich pelican gecko "
                                         "badger falcon marmot lizard toucan beaver").split())
    pack = good_pack(("S1",))
    pack["sections"][0]["text"] = long_fake
    out2, _ = go("k-means", kmeans_web(), provider=ScriptedProvider(pack))
    # القسم الإلزامي المنفصل عن مصادره يسقط ⇒ لا حزمة مكتملة
    assert out2["status"] == "failed" and out2["error"] == "unverifiable" and out2["pack"] is None


def test_model_expansion_is_hypothesis_only():
    web = Web(wiki=[(["quantum smoothing"], "Quantum smoothing", article("quantum smoothing"))])
    expand = {"canonical": "quantum smoothing", "synonyms": ["qsmooth"],
              "authors": ["Invented Person"], "domain": "statistics"}
    prov = ScriptedProvider(expand, good_pack())
    out, _ = go("qsmooth", web, provider=prov,
                options=ml.ResearchOptions(allow_model_expansion=True))
    assert out["status"] == "learned"
    assert out["recognition"]["authors"] == []        # مؤلف النموذج لم يؤكده مصدر
    assert out["recognition"]["strategy"] == "model_expansion"
    assert len(prov.calls) == 2
    # دون تفعيل الخيار لا يُستدعى النموذج عند غياب المصادر
    out2, p2 = go("qsmooth", Web(), provider=ScriptedProvider(expand))
    assert out2["status"] == "failed" and p2.calls == []


def test_model_expansion_keeps_reserved_strategy_slot(monkeypatch):
    """لا تمنع الاستراتيجيات الخمس السابقة الوصول إلى آخر ملاذ النموذجي."""
    expand = {"canonical": "unknown smoothing", "synonyms": ["unknown smooth"],
              "authors": [], "domain": "statistics"}
    provider = ScriptedProvider(expand)
    seen = []
    original = ml._run_strategy

    async def run_without_results(st, sid):
        seen.append(sid)
        if sid == "model_expansion":
            return await original(st, sid)
        st._log(sid, [], "no_results")
        return ml.assess_sources(st.profile.texts, [])

    monkeypatch.setattr(ml, "_run_strategy", run_without_results)
    out, _ = go(
        "Zorblax smoothing", Web(), provider=provider,
        options=ml.ResearchOptions(allow_model_expansion=True, max_strategies=6),
    )

    assert seen[-1] == "model_expansion"
    assert len(seen) == 6
    assert len(provider.calls) == 1
    assert out["status"] == "failed"  # لا مصادر فعلية؛ فرضية النموذج ليست دليلاً
