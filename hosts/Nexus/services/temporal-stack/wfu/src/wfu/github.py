"""HTTP to GitHub and the upstream hosts, and GitHub App authentication
(design §6.1).

Configuration comes from the environment, read at use time:
``WFU_REPO`` (``owner/name``), ``GITHUB_APP_CLIENT_ID``, ``WFU_APP_SLUG``,
``WFU_BOT_USER_ID``, and the App key at ``$CREDENTIALS_DIRECTORY/github-app-key``.

Redirects are followed by hand and never carry ``Authorization``: job logs
302 to a blob host that must not see the token.
"""

import asyncio
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from datetime import datetime, timedelta
from email.utils import parsedate_to_datetime
from typing import Any
from urllib.parse import urlsplit

import jwt
from temporalio.exceptions import ApplicationError

from wfu import errors

API = "https://api.github.com"
ORIGINS: dict[str, str] = {}
"""Origin rewrites (``https://api.github.com`` → a loopback URL); empty in
production, filled by tests."""
TIMEOUT = 60
MAX_REDIRECTS = 5

# Installation-token permission subsets, one per kind of activity (§6.1).
READ = {"contents": "read", "metadata": "read"}
PUSH = {"contents": "write", "pull_requests": "read", "metadata": "read"}
PULLS = {"contents": "read", "pull_requests": "write", "metadata": "read"}
PULLS_READ = {"contents": "read", "pull_requests": "read", "metadata": "read"}
CI = {"actions": "read", "pull_requests": "read", "metadata": "read"}
ISSUES = {"issues": "write", "metadata": "read"}
ISSUES_READ = {"issues": "read", "metadata": "read"}
ALL = {
    "contents": "write",
    "pull_requests": "write",
    "issues": "write",
    "actions": "read",
    "metadata": "read",
}
"""Every permission the bot uses (design §6.1)."""
SECONDARY_LIMIT_DELAY = 60
"""Seconds to wait on a secondary rate limit that names no delay ("wait
at least one minute")."""

TOKEN_MAX_AGE = 50 * 60
_tokens: dict[frozenset[tuple[str, str]], tuple[str, float]] = {}


def repo() -> str:
    return os.environ.get("WFU_REPO", "matteo-pacini/nixos-configs")


def owner() -> str:
    return repo().split("/", 1)[0]


def bot_login() -> str:
    return f"{os.environ['WFU_APP_SLUG']}[bot]"


def bot_email() -> str:
    """The noreply address GitHub maps to the App's bot user."""
    return f"{os.environ['WFU_BOT_USER_ID']}+{bot_login()}@users.noreply.github.com"


def is_bot_user(user: dict[str, Any] | None) -> bool:
    """The App's bot user: login, type and the stable user id."""
    return (
        bool(user)
        and user.get("login") == bot_login()
        and user.get("type") == "Bot"
        and str(user.get("id")) == os.environ["WFU_BOT_USER_ID"]
    )


def is_bot_content(item: dict[str, Any]) -> bool:
    """A comment or issue the App wrote: the bot user as author, and no
    ``performed_via_github_app`` naming another App."""
    # Whether GitHub sets performed_via_github_app on comments made with an
    # installation token is unverified, so its absence is accepted.
    app = item.get("performed_via_github_app")
    return is_bot_user(item.get("user")) and (
        not app or app.get("slug") == os.environ["WFU_APP_SLUG"]
    )


@dataclass
class Response:
    status: int
    headers: dict[str, str]
    body: bytes
    url: str

    def json(self) -> Any:
        return json.loads(self.body)

    def check(self) -> "Response":
        """Self when 2xx; otherwise an ApplicationError for the generic
        retry rules."""
        if 200 <= self.status < 300:
            return self
        raise ApplicationError(
            f"HTTP {self.status} from {_redact(self.url)}", type="HttpError"
        )


def _redact(url: str) -> str:
    u = urlsplit(url)
    return f"{u.scheme}://{u.netloc}{u.path}"


def _rewrite(url: str) -> str:
    for origin, target in ORIGINS.items():
        if (
            url == origin
            or url.startswith(origin + "/")
            or url.startswith(origin + "?")
        ):
            return target + url[len(origin) :]
    return url


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args: Any, **kwargs: Any) -> None:
        return None


_opener = urllib.request.build_opener(_NoRedirect())


def _transient(msg: str, delay: float | None = None) -> ApplicationError:
    return ApplicationError(
        msg,
        type=errors.GITHUB_TRANSIENT,
        next_retry_delay=timedelta(seconds=max(1, delay))
        if delay is not None
        else None,
    )


def auth_failed(msg: str) -> ApplicationError:
    return ApplicationError(msg, type=errors.GITHUB_AUTH_FAILED, non_retryable=True)


def _retry_delay(headers: dict[str, str]) -> float | None:
    if "retry-after" in headers:
        value = headers["retry-after"]
        try:
            return float(value)
        except ValueError:
            return parsedate_to_datetime(value).timestamp() - time.time()
    if headers.get("x-ratelimit-remaining") == "0" and "x-ratelimit-reset" in headers:
        return float(headers["x-ratelimit-reset"]) - time.time() + 1
    return None


def _open(
    method: str, url: str, headers: dict[str, str], data: bytes | None, stream: bool
):
    req = urllib.request.Request(
        _rewrite(url), data=data, method=method, headers=headers
    )
    try:
        resp = _opener.open(req, timeout=TIMEOUT)
    except urllib.error.HTTPError as e:
        resp = e
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        raise _transient(f"{method} {_redact(url)}: {type(e).__name__}") from None
    hdrs = {k.lower(): v for k, v in resp.headers.items()}
    if stream and 200 <= resp.status < 300:
        return resp.status, hdrs, resp
    try:
        body = resp.read()
    except (TimeoutError, OSError) as e:
        raise _transient(f"{method} {_redact(url)}: {type(e).__name__}") from None
    finally:
        resp.close()
    return resp.status, hdrs, body


def _request_sync(
    method: str,
    url: str,
    headers: dict[str, str],
    data: bytes | None,
    stream: bool = False,
):
    authed = "Authorization" in headers
    for _ in range(MAX_REDIRECTS + 1):
        status, hdrs, body = _open(method, url, headers, data, stream)
        if status in (301, 302, 303, 307, 308) and "location" in hdrs:
            url = urllib.parse.urljoin(url, hdrs["location"])
            headers = {k: v for k, v in headers.items() if k != "Authorization"}
            if status == 303:
                method, data = "GET", None
            continue
        if status >= 500:
            raise _transient(f"HTTP {status} from {_redact(url)}", _retry_delay(hdrs))
        if status in (403, 429):
            delay = _retry_delay(hdrs)
            if delay is None and (
                status == 429 or b"secondary rate limit" in body.lower()
            ):
                delay = SECONDARY_LIMIT_DELAY
            if delay is not None:
                raise _transient(f"rate limited by {_redact(url)}", delay)
        if status == 401 and authed and "Authorization" in headers:
            forget_tokens()
            raise auth_failed(f"HTTP 401 from {_redact(url)}")
        return status, hdrs, body, url
    raise _transient(f"too many redirects from {_redact(url)}")


async def request(
    method: str,
    url: str,
    *,
    token: str | None = None,
    body: Any = None,
    accept: str = "application/vnd.github+json",
    bearer: bool = False,
) -> Response:
    """One HTTP exchange, redirects followed without ``Authorization``.

    Raises GitHubTransient (with ``next_retry_delay`` from ``retry-after`` or
    ``x-ratelimit-reset``) on 5xx, network errors and rate limits, and
    GitHubAuthFailed on a 401 to an authenticated request. Other statuses
    are returned.
    """
    headers = {"Accept": accept, "User-Agent": "wfu"}
    if token:
        headers["Authorization"] = f"Bearer {token}" if bearer else f"token {token}"
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    status, hdrs, raw, final = await asyncio.to_thread(
        _request_sync, method, url, headers, data
    )
    return Response(status, hdrs, raw, final)


def open_stream(url: str):
    """A file-like 2xx body of ``url`` (anonymous, redirects followed), for
    use in a worker thread; raises like ``request``."""
    status, _, body, final = _request_sync(
        "GET", url, {"User-Agent": "wfu"}, None, stream=True
    )
    if not 200 <= status < 300:
        raise ApplicationError(f"HTTP {status} from {_redact(final)}", type="HttpError")
    return body


def _app_jwt() -> str:
    path = os.path.join(os.environ.get("CREDENTIALS_DIRECTORY", ""), "github-app-key")
    try:
        with open(path, "rb") as f:
            key = f.read()
        now = int(time.time())
        return jwt.encode(
            {
                "iat": now - 60,
                "exp": now + 540,
                "iss": os.environ["GITHUB_APP_CLIENT_ID"],
            },
            key,
            algorithm="RS256",
        )
    except (OSError, KeyError, ValueError, TypeError, jwt.PyJWTError) as e:
        raise auth_failed(f"App key unusable: {type(e).__name__}") from None


def forget_tokens() -> None:
    """Drop every cached installation token."""
    _tokens.clear()


async def token(permissions: dict[str, str]) -> str:
    """An installation token for ``WFU_REPO`` only, with exactly
    ``permissions``; cached for at most 50 minutes. Raises GitHubAuthFailed
    when the key, the installation or the grant is refused."""
    cache_key = frozenset(permissions.items())
    cached = _tokens.get(cache_key)
    if cached and cached[1] > time.time():
        return cached[0]
    app = _app_jwt()
    resp = await request(
        "GET", f"{API}/repos/{repo()}/installation", token=app, bearer=True
    )
    if resp.status != 200:
        raise auth_failed(f"installation lookup: HTTP {resp.status}")
    inst = resp.json()["id"]
    resp = await request(
        "POST",
        f"{API}/app/installations/{inst}/access_tokens",
        token=app,
        bearer=True,
        body={"repositories": [repo().split("/", 1)[1]], "permissions": permissions},
    )
    if resp.status != 201:
        raise auth_failed(f"access token: HTTP {resp.status}")
    data = resp.json()
    expires = time.time() + TOKEN_MAX_AGE
    if exp := data.get("expires_at"):
        expires = min(
            expires,
            datetime.fromisoformat(exp.replace("Z", "+00:00")).timestamp() - 300,
        )
    _tokens[cache_key] = (data["token"], expires)
    return data["token"]


async def api(
    method: str,
    path: str,
    permissions: dict[str, str],
    body: Any = None,
    accept: str = "application/vnd.github+json",
) -> Response:
    """``request`` to ``API + path`` with an installation token."""
    return await request(
        method, API + path, token=await token(permissions), body=body, accept=accept
    )


async def paginate(path: str, permissions: dict[str, str]) -> list[Any]:
    """Every item of a list endpoint, following ``Link: rel="next"``."""
    items: list[Any] = []
    sep = "&" if "?" in path else "?"
    url = f"{API}{path}{sep}per_page=100"
    tok = await token(permissions)
    while url:
        resp = (await request("GET", url, token=tok)).check()
        items.extend(resp.json())
        url = ""
        for part in resp.headers.get("link", "").split(","):
            if 'rel="next"' in part:
                url = part.split(";", 1)[0].strip()[1:-1]
    return items


async def graphql(
    query: str, variables: dict[str, Any], permissions: dict[str, str]
) -> Response:
    return await api(
        "POST", "/graphql", permissions, body={"query": query, "variables": variables}
    )
