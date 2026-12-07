"""A scripted GitHub / Hydra / GitLab / channels server on loopback.

One aiohttp app serves every upstream host under a path prefix
(``ORIGINS`` maps the real origins there); job logs redirect to a second
server, the blob host, which records the headers it receives.
"""

import asyncio
import itertools
import json
import re
import time
import urllib.parse
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

import jwt
from aiohttp import web

BOT = {"login": "wfu-test[bot]", "type": "Bot", "id": 4242}
APP = {"slug": "wfu-test", "id": 7}
OWNER = {"login": "owner", "type": "User"}


@dataclass
class Fault:
    method: str
    path: str
    """Regex searched in the request path (after the host prefix)."""
    status: int
    headers: dict[str, str] = field(default_factory=dict)
    times: int = 1
    body: Any = None


@dataclass
class Seen:
    method: str
    host: str
    path: str
    query: str
    headers: dict[str, str]
    body: Any
    at: float


class Hub:
    def __init__(self, public_key: bytes, client_id: str, repo: str) -> None:
        self.public_key = public_key
        self.client_id = client_id
        self.repo = repo
        self.faults: list[Fault] = []
        self.seen: list[Seen] = []
        self.blob_seen: list[Seen] = []
        self.ids = itertools.count(1000)
        self.installation_ok = True
        self.app_permissions = {
            "contents": "write",
            "pull_requests": "write",
            "issues": "write",
            "actions": "read",
            "metadata": "read",
        }
        """What the App was granted; a token asking for more is refused."""
        self.tokens: dict[str, dict[str, str]] = {}
        # GitHub state: keyed by "owner/repo"
        self.issues: dict[tuple[str, int], dict[str, Any]] = {}
        self.pulls: dict[tuple[str, int], dict[str, Any]] = {}
        self.pr_commits: dict[int, list[dict[str, Any]]] = {}
        self.comments: dict[int, dict[str, Any]] = {}
        self.compare: dict[tuple[str, str], str] = {}
        self.contents: dict[tuple[str, str], str] = {}
        self.discussions: dict[tuple[str, int], dict[str, Any] | None] = {}
        self.graphql_status = 200
        self.graphql_errors: list[dict[str, Any]] | None = None
        """Answered with HTTP 200 to every GraphQL query when set."""
        self.runs: list[dict[str, Any]] = []
        self.jobs: dict[int, list[dict[str, Any]]] = {}
        self.attempt_jobs: dict[tuple[int, int], list[dict[str, Any]]] = {}
        self.logs: dict[int, str] = {}
        self.blob_status = 200
        self.hydra: dict[tuple[str, str, str], list[dict[str, Any]]] = {}
        self.gitlab: dict[tuple[str, int], dict[str, Any]] = {}
        self.channel_release = "nixos-27.05pre1.aaaaaaaaaaaa"
        self.channel_rev = ""
        self.packages_br = b""
        self.on_pull_create: Callable[[], None] | None = None
        self.port = 0
        self.page_size = 100
        self.delays: list[tuple[str, float]] = []
        """(path regex, seconds) slept before answering."""
        self.blob_port = 0

    # --- helpers for tests ---------------------------------------------
    def origins(self) -> dict[str, str]:
        base = f"http://127.0.0.1:{self.port}"
        return {
            "https://api.github.com": f"{base}/gh",
            "https://hydra.nixos.org": f"{base}/hydra",
            "https://gitlab.gnome.org": f"{base}/gitlab",
            "https://channels.nixos.org": f"{base}/channels",
            "https://releases.nixos.org": f"{base}/releases",
        }

    def fail(
        self,
        method: str,
        path: str,
        status: int,
        times: int = 1,
        headers: dict[str, str] | None = None,
        body: Any = None,
    ) -> None:
        self.faults.append(Fault(method, path, status, headers or {}, times, body))

    def requests(self, method: str, pattern: str) -> list[Seen]:
        return [
            s for s in self.seen if s.method == method and re.search(pattern, s.path)
        ]

    def add_comment(
        self,
        issue: int,
        body: str,
        user: dict[str, Any] = BOT,
        app: dict[str, Any] | None = APP,
    ) -> int:
        cid = next(self.ids)
        self.comments[cid] = {
            "id": cid,
            "issue": issue,
            "body": body,
            "user": user,
            "performed_via_github_app": app,
        }
        return cid

    def comments_on(self, issue: int, bot_only: bool = True) -> list[dict[str, Any]]:
        return [
            c
            for c in self.comments.values()
            if c["issue"] == issue and (not bot_only or c["user"] == BOT)
        ]

    def our_pulls(self) -> list[dict[str, Any]]:
        return [p for (r, _), p in self.pulls.items() if r == self.repo]

    def add_pull(
        self,
        head: str,
        sha: str,
        state: str = "open",
        merged: bool = False,
        draft: bool = False,
        user: dict[str, Any] = BOT,
    ) -> dict[str, Any]:
        n = next(self.ids)
        pr = {
            "number": n,
            "node_id": f"PR_{n}",
            "state": state,
            "merged": merged,
            "merged_at": "2026-12-01T00:00:00Z" if merged else None,
            "draft": draft,
            "user": user,
            "head": {"ref": head, "sha": sha},
            "base": {"ref": "master"},
            "body": "",
            "title": "",
            "mergeable": True,
            "requested_reviewers": [],
        }
        self.pulls[(self.repo, n)] = pr
        return pr

    # --- server ------------------------------------------------------------
    def _fault(self, method: str, path: str) -> Fault | None:
        for f in self.faults:
            if f.times > 0 and f.method == method and re.search(f.path, path):
                f.times -= 1
                return f
        return None

    async def handle(self, request: web.Request) -> web.StreamResponse:
        host, _, path = request.raw_path.split("?", 1)[0].lstrip("/").partition("/")
        path = "/" + path
        body = None
        if request.can_read_body:
            raw = await request.read()
            try:
                body = json.loads(raw)
            except ValueError:
                body = raw
        self.seen.append(
            Seen(
                request.method,
                host,
                path,
                request.query_string,
                dict(request.headers),
                body,
                time.time(),
            )
        )
        for pattern, seconds in self.delays:
            if re.search(pattern, path):
                await asyncio.sleep(seconds)
        if f := self._fault(request.method, path):
            return web.json_response(
                f.body if f.body is not None else {"message": "fault"},
                status=f.status,
                headers=f.headers,
            )
        try:
            handler = getattr(self, f"_{host}")
        except AttributeError:
            raise web.HTTPNotFound() from None
        return await handler(request, path, body)

    def _token_perms(self, request: web.Request) -> dict[str, str] | None:
        auth = request.headers.get("Authorization", "")
        return (
            self.tokens.get(auth.removeprefix("token "))
            if auth.startswith("token ")
            else None
        )

    _PERMS = (
        (r"/issues/\d+(/comments)?|/issues/comments/\d+", ("issues", "pull_requests")),
        (r"/pulls.*", ("pull_requests",)),
        (r"/actions/.*", ("actions",)),
        (r"/(contents|compare)/.*", ("contents",)),
    )

    def _permitted(
        self, method: str, path: str, body: Any, perms: dict[str, str]
    ) -> bool:
        """GitHub's per-endpoint permissions for our repository: any one of
        the listed permissions, ``write`` for anything but GET."""
        level = {"read"} if method == "GET" else set()
        level.add("write")
        if path == "/graphql":
            if "convertPullRequestToDraft" in body["query"]:
                return perms.get("pull_requests") == "write"
            return True
        m = re.fullmatch(r"/repos/([^/]+/[^/]+)(/.*)?", path)
        if not m or m[1].lower() != self.repo:
            return True
        for pattern, names in self._PERMS:
            if re.fullmatch(pattern, m[2] or ""):
                return any(perms.get(n) in level for n in names)
        return True

    async def _gitsrv(self, request: web.Request, path: str, body: Any) -> web.Response:
        return web.Response(status=403, text="denied")

    async def _gh(
        self, request: web.Request, path: str, body: Any
    ) -> web.StreamResponse:
        auth = request.headers.get("Authorization", "")
        if path.endswith("/installation") or path.startswith("/app/"):
            claims = jwt.decode(
                auth.removeprefix("Bearer "), self.public_key, algorithms=["RS256"]
            )
            assert claims["iss"] == self.client_id
            if path.endswith("/installation"):
                if not self.installation_ok:
                    return web.json_response({}, status=404)
                return web.json_response({"id": 1})
            rank = {"read": 1, "write": 2}
            for perm, level in body["permissions"].items():
                if rank[level] > rank.get(self.app_permissions.get(perm, ""), 0):
                    return web.json_response(
                        {"message": "The permissions requested are not granted"},
                        status=422,
                    )
            tok = f"ghs_fake{next(self.ids)}"
            self.tokens[tok] = body["permissions"]
            assert body["repositories"] == [self.repo.split("/")[1]]
            return web.json_response(
                {"token": tok, "expires_at": "2099-01-01T00:00:00Z"}, status=201
            )
        if auth and self._token_perms(request) is None:
            return web.json_response({"message": "Bad credentials"}, status=401)
        if auth and not self._permitted(
            request.method, path, body, self._token_perms(request)
        ):
            return web.json_response(
                {"message": "Resource not accessible by integration"}, status=403
            )
        if path == "/graphql":
            return self._graphql(body)
        m = re.fullmatch(r"/repos/([^/]+/[^/]+)(/.*)?", path)
        if not m:
            raise web.HTTPNotFound()
        repo, rest = m[1].lower(), m[2] or ""
        q = request.query
        if rm := re.fullmatch(r"/issues/(\d+)", rest):
            n = int(rm[1])
            if request.method == "PATCH":
                self.issues[(repo, n)].update(body)
            if (repo, n) in self.issues:
                return web.json_response(self.issues[(repo, n)])
            if (repo, n) in self.pulls:
                return web.json_response(self.pulls[(repo, n)] | {"pull_request": {}})
            raise web.HTTPNotFound()
        if rm := re.fullmatch(r"/issues/(\d+)/comments", rest):
            n = int(rm[1])
            if request.method == "POST":
                cid = self.add_comment(n, body["body"])
                return web.json_response(self.comments[cid], status=201)
            items = [c for c in self.comments.values() if c["issue"] == n]
            page = int(q.get("page", "1"))
            size = min(self.page_size, int(q.get("per_page", "30")))
            headers = {}
            if page * size < len(items):
                nxt = f"https://api.github.com{path}?per_page={q.get('per_page', '30')}&page={page + 1}"
                headers["Link"] = f'<{nxt}>; rel="next"'
            return web.json_response(
                items[(page - 1) * size : page * size], headers=headers
            )
        if rm := re.fullmatch(r"/issues/comments/(\d+)", rest):
            c = self.comments[int(rm[1])]
            c["body"] = body["body"]
            return web.json_response(c)
        if rest == "/pulls":
            if request.method == "POST":
                for p in self.our_pulls():
                    if p["head"]["ref"] == body["head"] and p["state"] == "open":
                        return web.json_response(
                            {"message": "A pull request already exists"}, status=422
                        )
                pr = self.add_pull(
                    body["head"],
                    self.branch_head(body["head"]),
                    draft=body.get("draft", False),
                )
                pr |= {"body": body["body"], "title": body["title"]}
                if self.on_pull_create:
                    self.on_pull_create()
                return web.json_response(pr, status=201)
            head = q.get("head", "").partition(":")[2]
            # The list endpoint has merged_at but no merged field.
            return web.json_response(
                [
                    {k: v for k, v in p.items() if k != "merged"}
                    for p in self.our_pulls()
                    if p["head"]["ref"] == head
                ]
            )
        if rm := re.fullmatch(r"/pulls/(\d+)", rest):
            n = int(rm[1])
            if (repo, n) not in self.pulls:
                raise web.HTTPNotFound()
            if request.method == "PATCH":
                self.pulls[(repo, n)].update(body)
            return web.json_response(self.pulls[(repo, n)])
        if rm := re.fullmatch(r"/pulls/(\d+)/requested_reviewers", rest):
            self.pulls[(repo, int(rm[1]))]["requested_reviewers"] = [
                {"login": r} for r in body["reviewers"]
            ]
            return web.json_response({}, status=201)
        if rm := re.fullmatch(r"/pulls/(\d+)/commits", rest):
            return web.json_response(self.pr_commits.get(int(rm[1]), []))
        if rm := re.fullmatch(r"/compare/([0-9a-f]+)\.\.\.([0-9a-f]+)", rest):
            if (rm[1], rm[2]) not in self.compare:
                raise web.HTTPNotFound()
            return web.json_response(
                {"status": self.compare[(rm[1], rm[2])], "files": []}
            )
        if rm := re.fullmatch(r"/contents/(.+)", rest):
            text = self.contents.get((rm[1], q.get("ref", "")))
            if text is None:
                raise web.HTTPNotFound()
            return web.Response(text=text)
        if rest == "/actions/workflows/pr-build.yml/runs":
            runs = [
                r
                for r in self.runs
                if r["head_sha"] == q["head_sha"] and r["event"] == q["event"]
            ]
            return web.json_response({"total_count": len(runs), "workflow_runs": runs})
        if rm := re.fullmatch(r"/actions/runs/(\d+)", rest):
            for r in self.runs:
                if r["id"] == int(rm[1]):
                    return web.json_response(r)
            raise web.HTTPNotFound()
        if rm := re.fullmatch(r"/actions/runs/(\d+)/jobs", rest):
            assert q.get("filter", "latest") == "latest"
            return web.json_response({"jobs": self.jobs.get(int(rm[1]), [])})
        if rm := re.fullmatch(r"/actions/runs/(\d+)/attempts/(\d+)/jobs", rest):
            key = (int(rm[1]), int(rm[2]))
            return web.json_response(
                {"jobs": self.attempt_jobs.get(key, self.jobs.get(key[0], []))}
            )
        if rm := re.fullmatch(r"/actions/jobs/(\d+)/logs", rest):
            if int(rm[1]) not in self.logs:
                raise web.HTTPNotFound()
            raise web.HTTPFound(f"http://127.0.0.1:{self.blob_port}/blob/{rm[1]}?sig=x")
        raise web.HTTPNotFound()

    branch_head: Callable[[str], str] = staticmethod(lambda branch: "0" * 40)

    def _graphql(self, body: dict[str, Any]) -> web.Response:
        if self.graphql_status != 200:
            return web.json_response({"message": "no"}, status=self.graphql_status)
        if self.graphql_errors is not None:
            return web.json_response({"data": None, "errors": self.graphql_errors})
        q, v = body["query"], body["variables"]
        if "convertPullRequestToDraft" in q:
            for p in self.pulls.values():
                if p.get("node_id") == v["id"]:
                    p["draft"] = True
            return web.json_response(
                {
                    "data": {
                        "convertPullRequestToDraft": {"pullRequest": {"isDraft": True}}
                    }
                }
            )
        key = (f"{v['owner']}/{v['name']}".lower(), v["number"])
        if key not in self.discussions:
            return web.json_response(
                {
                    "data": {"repository": {"discussion": None}},
                    "errors": [{"type": "NOT_FOUND"}],
                }
            )
        d = self.discussions[key]
        if d is None:
            return web.json_response({"data": None, "errors": [{"type": "FORBIDDEN"}]})
        return web.json_response({"data": {"repository": {"discussion": d}}})

    async def _hydra(self, request: web.Request, path: str, body: Any) -> web.Response:
        q = request.query
        assert path == "/api/latestbuilds" and q["nr"] == "1"
        return web.json_response(
            self.hydra.get((q["project"], q["jobset"], q["job"]), [])
        )

    async def _gitlab(self, request: web.Request, path: str, body: Any) -> web.Response:
        m = re.fullmatch(r"/api/v4/projects/([^/]+)/merge_requests/?(\d+)?", path)
        assert m
        if m[2]:
            return web.json_response({"message": "406"}, status=406)
        iid = int(request.query["iids[]"])
        mr = self.gitlab.get((urllib.parse.unquote(m[1]), iid))
        return web.json_response([mr] if mr else [])

    async def _channels(
        self, request: web.Request, path: str, body: Any
    ) -> web.StreamResponse:
        assert path == "/nixos-unstable/git-revision"
        raise web.HTTPFound(
            f"https://releases.nixos.org/nixos/unstable/{self.channel_release}/git-revision"
        )

    async def _releases(
        self, request: web.Request, path: str, body: Any
    ) -> web.Response:
        if path.endswith("/git-revision"):
            return web.Response(text=self.channel_rev)
        if path.endswith("/packages.json.br"):
            return web.Response(body=self.packages_br, content_type="application/json")
        raise web.HTTPNotFound()

    async def blob(self, request: web.Request) -> web.Response:
        self.blob_seen.append(
            Seen(
                request.method,
                "blob",
                request.path,
                request.query_string,
                dict(request.headers),
                None,
                time.time(),
            )
        )
        if self.blob_status != 200:
            return web.Response(status=self.blob_status)
        return web.Response(text=self.logs[int(request.match_info["job"])])

    async def start(self) -> None:
        app = web.Application()
        app.router.add_route("*", "/{tail:.*}", self.handle)
        blob = web.Application()
        blob.router.add_get("/blob/{job}", self.blob)
        self._runners = []
        for a in (app, blob):
            # A handler still in a test's delay (G03: 30 s) is cancelled at
            # stop instead of awaited for up to the default 60 s.
            runner = web.AppRunner(a, shutdown_timeout=1)
            await runner.setup()
            site = web.TCPSite(runner, "127.0.0.1", 0)
            await site.start()
            self._runners.append(runner)
        self.port = self._runners[0].addresses[0][1]
        self.blob_port = self._runners[1].addresses[0][1]

    async def stop(self) -> None:
        for r in self._runners:
            await r.cleanup()
