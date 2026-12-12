"""اختبارات world_net: SSRF، قائمة السماح، التحويلات، DNS rebinding، الأحجام. بلا شبكة حقيقية (transport/resolver حقنان)."""
import os, sys, unittest
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import world_net as N

PUB = "93.184.216.34"


def resolver_of(mapping, calls=None):
    def r(host, port):
        if calls is not None: calls.append(host)
        v = mapping.get(host)
        if v is None: raise N.NetError("dns_failed", host)
        return v if isinstance(v, list) else [v]
    return r


class IpTests(unittest.TestCase):
    def test_public_vs_private(self):
        for bad in ["127.0.0.1", "10.0.0.5", "172.16.3.4", "192.168.1.1", "169.254.169.254", "0.0.0.0", "100.64.0.1", "224.0.0.1", "::1", "fe80::1", "fc00::1", "::ffff:127.0.0.1", "::ffff:10.1.2.3", "::", "not-an-ip", "2002:7f00:0001::1"]:
            self.assertFalse(N.is_public_ip(bad), bad)
        for good in [PUB, "8.8.8.8", "2606:4700:4700::1111"]:
            self.assertTrue(N.is_public_ip(good), good)


class CheckUrlTests(unittest.TestCase):
    def check(self, url, mapping=None):
        return N.check_url(url, resolver=resolver_of(mapping or {"api.openalex.org": PUB, "en.wikipedia.org": PUB}))

    def test_valid(self):
        host, path, ips = self.check("https://api.openalex.org/works?search=ai")
        self.assertEqual((host, path, ips), ("api.openalex.org", "/works?search=ai", [PUB]))

    def test_rejections(self):
        cases = {
            "http://api.openalex.org/works": "scheme_not_allowed", "ftp://api.openalex.org/x": "scheme_not_allowed", "file:///etc/passwd": "scheme_not_allowed",
            "https://user:pw@api.openalex.org/": "userinfo_not_allowed", "https://api.openalex.org@evil.com/": "userinfo_not_allowed",
            "https://api.openalex.org:8443/": "port_not_allowed", "https://127.0.0.1/": "ip_literal_not_allowed", "https://[::1]/": "ip_literal_not_allowed",
            "https://169.254.169.254/latest/meta-data/": "ip_literal_not_allowed", "https://localhost/": "host_not_allowed", "https://evil.example.com/": "host_not_allowed",
            "https://api.openalex.org.evil.com/": "host_not_allowed", "https://sub.api.openalex.org/": "host_not_allowed", "": "bad_url", "https://api.openalex.org/a b": "bad_url",
            "https://api.openalex.org/\r\nHost: x": "bad_url",
        }
        for url, code in cases.items():
            with self.assertRaises(N.NetError, msg=url) as cm: self.check(url)
            self.assertEqual(cm.exception.code, code, url)

    def test_dns_resolving_to_private_is_rejected(self):
        for ip in ["127.0.0.1", "10.0.0.8", "169.254.169.254", "::ffff:192.168.0.1", [PUB, "127.0.0.1"]]:
            with self.assertRaises(N.NetError) as cm: self.check("https://api.openalex.org/", {"api.openalex.org": ip})
            self.assertEqual(cm.exception.code, "private_address", ip)

    def test_trailing_dot_and_case_normalised(self):
        host, _, _ = self.check("https://API.OpenAlex.org./works")
        self.assertEqual(host, "api.openalex.org")


class SafeGetTests(unittest.TestCase):
    def test_success_connects_to_validated_ip_only(self):
        seen = []
        def tr(host, ip, path, headers, timeout, max_bytes):
            seen.append((host, ip, path)); return 200, {}, b'{"ok":1}'
        body, final = N.safe_get("https://api.openalex.org/works?x=1", resolver=resolver_of({"api.openalex.org": PUB}), transport=tr)
        self.assertEqual(body, b'{"ok":1}'); self.assertEqual(seen, [("api.openalex.org", PUB, "/works?x=1")])

    def test_dns_rebinding_second_answer_is_never_used(self):
        answers = iter([[PUB], ["127.0.0.1"], ["127.0.0.1"]]); used = []
        def res(host, port): return next(answers)
        def tr(host, ip, path, headers, timeout, max_bytes): used.append(ip); return 200, {}, b"x"
        N.safe_get("https://api.openalex.org/", resolver=res, transport=tr)
        self.assertEqual(used, [PUB])    # حُلّ الاسم مرة واحدة والاتصال بالعنوان المتحقق منه نفسه

    def test_redirect_to_private_or_disallowed_is_blocked(self):
        for loc, code in [("https://evil.example.com/x", "host_not_allowed"), ("https://169.254.169.254/", "ip_literal_not_allowed"), ("http://api.openalex.org/x", "scheme_not_allowed"), ("https://api.crossref.org/x", "private_address")]:
            def tr(host, ip, path, headers, timeout, max_bytes, loc=loc):
                return (302, {"location": loc}, b"") if host == "api.openalex.org" else (200, {}, b"leak")
            res = resolver_of({"api.openalex.org": PUB, "api.crossref.org": "10.0.0.9"})
            with self.assertRaises(N.NetError, msg=loc) as cm: N.safe_get("https://api.openalex.org/", resolver=res, transport=tr)
            self.assertEqual(cm.exception.code, code, loc)

    def test_safe_redirect_followed_and_loop_capped(self):
        res = resolver_of({"api.openalex.org": PUB, "api.crossref.org": PUB})
        def tr(host, ip, path, headers, timeout, max_bytes):
            return (302, {"location": "https://api.crossref.org/final"}, b"") if host == "api.openalex.org" else (200, {}, b"done")
        body, final = N.safe_get("https://api.openalex.org/", resolver=res, transport=tr)
        self.assertEqual((body, final), (b"done", "https://api.crossref.org/final"))
        loop = lambda host, ip, path, headers, timeout, max_bytes: (302, {"location": "https://api.openalex.org/again"}, b"")
        with self.assertRaises(N.NetError) as cm: N.safe_get("https://api.openalex.org/", resolver=res, transport=loop)
        self.assertEqual(cm.exception.code, "too_many_redirects")

    def test_status_and_size_limits(self):
        res = resolver_of({"api.openalex.org": PUB})
        with self.assertRaises(N.NetError) as cm: N.safe_get("https://api.openalex.org/", resolver=res, transport=lambda *a: (503, {}, b""))
        self.assertEqual(cm.exception.code, "http_503")
        def big(host, ip, path, headers, timeout, max_bytes): raise N.NetError("too_large", "x")
        with self.assertRaises(N.NetError) as cm: N.safe_get("https://api.openalex.org/", resolver=res, transport=big)
        self.assertEqual(cm.exception.code, "too_large")

    def test_headers_are_get_only_no_cookies_identity_encoding(self):
        got = {}
        def tr(host, ip, path, headers, timeout, max_bytes): got.update(headers); return 200, {}, b"1"
        N.safe_get("https://api.openalex.org/", resolver=resolver_of({"api.openalex.org": PUB}), transport=tr)
        self.assertEqual(got["Accept-Encoding"], "identity"); self.assertNotIn("Cookie", got); self.assertNotIn("Authorization", got)


if __name__ == "__main__":
    unittest.main()
