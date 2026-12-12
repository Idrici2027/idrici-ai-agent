"""world_net.py — جلب آمن للمصادر الخارجية (قراءة فقط) لدار الثقافة.

لماذا وحدة مستقلة: البحث الخارجي يجب أن يمرّ من الخادم فقط، وأن لا يستطيع أي طلب (حتى لو جاء رابطه من نتيجة بحث
أو من مستخدم) الوصول إلى شبكة الخادم الداخلية. الضمانات المنفّذة فعلاً (ومختبَرة في test_world_net.py):
  • https فقط، بلا userinfo، والمنفذ 443 فقط.
  • قائمة سماح صريحة للمضيفين (OpenAlex / Crossref / arXiv / Wikipedia افتراضياً)؛ لا مضيف خارجها.
  • كل عناوين IP التي يحلّ إليها الاسم يجب أن تكون عامة: يُرفض loopback/private/link-local (يشمل 169.254.169.254)/multicast/reserved/
    unspecified/CGNAT، وعناوين IPv6 المُعنونة بـ IPv4 (::ffff:127.0.0.1) وغيرها.
  • مقاومة DNS rebinding: يُحلّ الاسم مرة واحدة ويُتصل بذلك الـIP نفسه (مع SNI/فحص الشهادة للاسم الأصلي)، لا بإعادة الحل.
  • التحويلات (redirects) تُتبع يدوياً حتى ٣ مرات، وكل وجهة تمرّ بالفحوص نفسها.
  • سقف للحجم (يُقرأ بحد أقصى ثم يُرفض ما يتجاوزه) ومهلة لكل طلب، وبلا ضغط (identity) كي لا تنفجر الحمولة.
  • GET فقط: لا كتابة ولا نشر ولا تسجيل دخول ولا cookies.
"""
from __future__ import annotations

import http.client
import ipaddress
import socket
import ssl
import urllib.parse
from typing import Any, Callable

DEFAULT_ALLOWED_HOSTS: frozenset[str] = frozenset({
    "api.openalex.org", "api.crossref.org", "export.arxiv.org", "ar.wikipedia.org", "en.wikipedia.org",
})
USER_AGENT = "IdriciWorldCulture/1.0 (educational read-only; mailto:contact-not-set)"
MAX_REDIRECTS = 3
DEFAULT_MAX_BYTES = 512 * 1024
DEFAULT_TIMEOUT = 8.0

Resolver = Callable[[str, int], list[str]]
Transport = Callable[[str, str, str, dict, float, int], "tuple[int, dict, bytes]"]


class NetError(Exception):
    def __init__(self, code: str, message: str = ""):
        super().__init__(message or code)
        self.code = code
        self.message = message or code


_CGNAT = ipaddress.ip_network("100.64.0.0/10")


def is_public_ip(value: str) -> bool:
    """True فقط لعنوان عام قابل للتوجيه على الإنترنت."""
    try:
        ip = ipaddress.ip_address(value.split("%")[0])
    except ValueError:
        return False
    if isinstance(ip, ipaddress.IPv6Address):
        if ip.ipv4_mapped is not None:
            return is_public_ip(str(ip.ipv4_mapped))
        if ip.sixtofour is not None and not is_public_ip(str(ip.sixtofour)):
            return False
        if ip.teredo is not None:
            return False
    if (ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_multicast or ip.is_reserved or ip.is_unspecified
            or getattr(ip, "is_site_local", False)):
        return False
    if isinstance(ip, ipaddress.IPv4Address) and ip in _CGNAT:
        return False
    return ip.is_global


def system_resolver(host: str, port: int) -> list[str]:
    try:
        infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except socket.gaierror as e:
        raise NetError("dns_failed", f"تعذّر حل الاسم {host}") from e
    return list(dict.fromkeys(i[4][0] for i in infos))


def check_url(url: str, allowed_hosts: frozenset[str] | set[str] = DEFAULT_ALLOWED_HOSTS,
              resolver: Resolver = system_resolver) -> tuple[str, str, list[str]]:
    """يتحقق من الرابط ويعيد (host, path_and_query, ips_عامة). يرفع NetError عند أي مخالفة."""
    if not isinstance(url, str) or not url or len(url) > 2048 or any(c in url for c in "\r\n\t\x00 "):
        raise NetError("bad_url", "رابط غير صالح")
    p = urllib.parse.urlsplit(url)
    if p.scheme != "https":
        raise NetError("scheme_not_allowed", "https فقط")
    if p.username or p.password or "@" in (p.netloc or ""):
        raise NetError("userinfo_not_allowed", "الرابط يحمل بيانات دخول")
    try:
        port = p.port
    except ValueError as e:
        raise NetError("bad_url", "منفذ غير صالح") from e
    if port not in (None, 443):
        raise NetError("port_not_allowed", "المنفذ غير مسموح")
    host = (p.hostname or "").lower().rstrip(".")
    if not host:
        raise NetError("bad_url", "مضيف فارغ")
    try:
        ipaddress.ip_address(host)
        raise NetError("ip_literal_not_allowed", "عناوين IP المباشرة غير مسموحة")
    except ValueError:
        pass
    if host not in allowed_hosts:
        raise NetError("host_not_allowed", f"المضيف غير مدرج في قائمة السماح: {host}")
    ips = resolver(host, 443)
    if not ips:
        raise NetError("dns_failed", "لا عناوين")
    bad = [i for i in ips if not is_public_ip(i)]
    if bad:
        raise NetError("private_address", "الاسم يحل إلى عنوان غير عام")
    path = p.path or "/"
    if p.query:
        path += "?" + p.query
    return host, path, ips


class _PinnedHTTPSConnection(http.client.HTTPSConnection):
    """يتصل بـIP محدد مسبقاً (تفادياً لإعادة الحل) ويتحقق من شهادة الاسم الأصلي عبر SNI."""

    def __init__(self, host: str, ip: str, timeout: float):
        super().__init__(host, 443, timeout=timeout, context=ssl.create_default_context())
        self._pinned_ip = ip

    def connect(self) -> None:  # noqa: D401
        sock = socket.create_connection((self._pinned_ip, 443), self.timeout)
        self.sock = self._context.wrap_socket(sock, server_hostname=self.host)


def real_transport(host: str, ip: str, path: str, headers: dict, timeout: float, max_bytes: int) -> tuple[int, dict, bytes]:
    conn = _PinnedHTTPSConnection(host, ip, timeout)
    try:
        conn.request("GET", path, headers=headers)
        resp = conn.getresponse()
        hdrs = {k.lower(): v for k, v in resp.getheaders()}
        if resp.status in (301, 302, 303, 307, 308):
            return resp.status, hdrs, b""
        clen = hdrs.get("content-length")
        if clen and clen.isdigit() and int(clen) > max_bytes:
            raise NetError("too_large", "الاستجابة أكبر من الحد")
        body = resp.read(max_bytes + 1)
        if len(body) > max_bytes:
            raise NetError("too_large", "الاستجابة أكبر من الحد")
        return resp.status, hdrs, body
    except NetError:
        raise
    except (OSError, http.client.HTTPException, ssl.SSLError) as e:
        raise NetError("network_error", f"{type(e).__name__}: {str(e)[:120]}") from e
    finally:
        conn.close()


def safe_get(url: str, *, allowed_hosts: frozenset[str] | set[str] = DEFAULT_ALLOWED_HOSTS, resolver: Resolver = system_resolver,
             transport: Transport = real_transport, timeout: float = DEFAULT_TIMEOUT, max_bytes: int = DEFAULT_MAX_BYTES,
             max_redirects: int = MAX_REDIRECTS) -> tuple[bytes, str]:
    """GET آمن. يعيد (body, final_url). أي رفض يرفع NetError برمز ثابت."""
    cur = url
    headers = {"User-Agent": USER_AGENT, "Accept": "application/json, application/atom+xml, text/xml;q=0.9, */*;q=0.1", "Accept-Encoding": "identity"}
    for _ in range(max_redirects + 1):
        host, path, ips = check_url(cur, allowed_hosts, resolver)
        last: NetError | None = None
        for ip in ips[:3]:
            try:
                status, hdrs, body = transport(host, ip, path, headers, timeout, max_bytes)
                break
            except NetError as e:
                last = e
                if e.code == "too_large":
                    raise
        else:
            raise last or NetError("network_error", "فشل الاتصال")
        if status in (301, 302, 303, 307, 308):
            loc = hdrs.get("location")
            if not loc:
                raise NetError("bad_redirect", "تحويل بلا وجهة")
            cur = urllib.parse.urljoin(cur, loc)
            continue
        if status != 200:
            raise NetError(f"http_{status}", f"استجابة HTTP {status}")
        return body, cur
    raise NetError("too_many_redirects", "تحويلات كثيرة")


def make_fetcher(**kw: Any) -> Callable[[str], bytes]:
    """مُنشئ دالة fetch(url)->bytes بإعدادات ثابتة (للاختبار أو للإنتاج)."""
    def fetch(url: str) -> bytes:
        return safe_get(url, **kw)[0]
    return fetch
