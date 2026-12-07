"""The VM test's upstream world (test.nix, internet node): wfu's scripted
GitHub/Hydra/GitLab/channels fake (wfu/tests/fakes/hub.py) behind TLS on
:443, dispatched on the Host header; the repository itself over smart HTTP
(git http-backend) as github.com; and a plain control API on
127.0.0.1:8080 through which the test script plays upstream, CI and the
owner.

Environment: FAKEGH_CERT, FAKEGH_KEY (TLS), FAKEGH_APP_PUBLIC_KEY (the App
key's public half, to verify the worker's JWTs), FAKEGH_COMMITS_SH (the
repo's commits.sh, seeded on master), FAKEGH_STATE (a directory).
"""

import asyncio
import base64
import os
import re
import ssl
from pathlib import Path

from aiohttp import web

from tests.fakes.gitremote import Remote
from tests.fakes.hub import Hub

REPO = "matteo-pacini/nixos-configs"
CLIENT_ID = "Iv1.test"
UPSTREAM = ("up/stream", 1)
TAG_FILE = "overlays/a.nix"
# Built, not written out: tests/repo/wait-for.sh greps for the marker.
MARKER = "WAIT" + "-FOR"
TAGGED = f"""{{ pkgs, ... }}:
{{
  # Pin foo until upstream fixes it.
  # {MARKER} merged: up/stream#1
  foo = pkgs.foo.overrideAttrs {{ doCheck = false; }};
  bar = 1;
}}
"""
# Never met: master keeps a tag after the merge, or the scan that follows
# it finds none and holds as SuspiciousScan.
OTHER = ("other/repo", 2)
OTHER_FILE = "overlays/b.nix"
OTHER_TAGGED = f"""{{ pkgs, ... }}:
{{
  # {MARKER} closed: other/repo#2
  baz = pkgs.baz;
}}
"""
LOCK = (
    '{"nodes": {"root": {"inputs": {"nixpkgs": "nixpkgs_2", "nixpkgs-master": "nixpkgs-master"}},'
    ' "nixpkgs_2": {"locked": {"rev": "' + "1" * 40 + '"}},'
    ' "nixpkgs-master": {"locked": {"rev": "'
    + "2" * 40
    + '"}}}, "root": "root", "version": 7}\n'
)
HOSTS = {
    "api.github.com": "gh",
    "hydra.nixos.org": "hydra",
    "gitlab.gnome.org": "gitlab",
    "channels.nixos.org": "channels",
    "releases.nixos.org": "releases",
}


class VmHub(Hub):
    """The hub, with a PR's head and commits read from the real remote."""

    remote: Remote

    async def _gh(self, request, path, body):
        if m := re.fullmatch(rf"/repos/{REPO}/pulls/(\d+)(/commits)?", path):
            pr = self.pulls.get((REPO, int(m[1])))
            if pr and pr["state"] == "open":
                ref = pr["head"]["ref"]
                pr["head"]["sha"] = self.remote.head(ref) or pr["head"]["sha"]
                self.pr_commits[pr["number"]] = commits(self.remote, ref)
        return await super()._gh(request, path, body)


def commits(remote: Remote, branch: str) -> list[dict]:
    out = remote.q("log", "--format=%H %ae %ce", f"master..refs/heads/{branch}", "--")
    return [
        {
            "sha": sha,
            "commit": {"author": {"email": a}, "committer": {"email": c}},
        }
        for sha, a, c in (line.split() for line in out.splitlines())
    ]


async def git_backend(request: web.Request, hub: Hub, root: Path) -> web.Response:
    env = {
        "PATH": os.environ["PATH"],
        "GIT_PROJECT_ROOT": str(root),
        "GIT_HTTP_EXPORT_ALL": "1",
        "PATH_INFO": request.path,
        "REQUEST_METHOD": request.method,
        "QUERY_STRING": request.query_string,
        "CONTENT_TYPE": request.headers.get("Content-Type", ""),
        "HTTP_CONTENT_ENCODING": request.headers.get("Content-Encoding", ""),
        "GIT_PROTOCOL": request.headers.get("Git-Protocol", ""),
    }
    scheme, _, cred = request.headers.get("Authorization", "").partition(" ")
    if scheme.lower() == "basic":
        user, _, token = base64.b64decode(cred).decode().partition(":")
        if (
            user == "x-access-token"
            and hub.tokens.get(token, {}).get("contents") == "write"
        ):
            env["REMOTE_USER"] = user
    pushing = "git-receive-pack" in (request.path + request.query_string)
    if pushing and "REMOTE_USER" not in env:
        return web.Response(
            status=401, headers={"WWW-Authenticate": 'Basic realm="fakegh"'}
        )
    proc = await asyncio.create_subprocess_exec(
        "git",
        "http-backend",
        env=env,
        stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE,
    )
    out, _ = await proc.communicate(await request.read())
    head, _, payload = out.partition(b"\r\n\r\n")
    status, headers = 200, {}
    for line in head.decode().split("\r\n"):
        name, _, value = line.partition(":")
        if name.lower() == "status":
            status = int(value.split()[0])
        else:
            headers[name] = value.strip()
    return web.Response(status=status, body=payload, headers=headers)


async def main() -> None:
    state = Path(os.environ["FAKEGH_STATE"])
    hub = VmHub(Path(os.environ["FAKEGH_APP_PUBLIC_KEY"]).read_bytes(), CLIENT_ID, REPO)
    hub.remote = remote = Remote(state)
    hub.branch_head = lambda b: remote.head(b) or "0" * 40
    owner_dir = state / "git" / REPO.split("/")[0]
    owner_dir.mkdir(parents=True)
    (owner_dir / "nixos-configs.git").symlink_to(remote.bare)
    remote.commit(
        "master",
        {
            "flake.lock": LOCK,
            ".github/scripts/lint/commits.sh": Path(
                os.environ["FAKEGH_COMMITS_SH"]
            ).read_text(),
            "AGENTS.md": "# Agent Instructions\n",
            TAG_FILE: TAGGED,
            OTHER_FILE: OTHER_TAGGED,
        },
        "chore(test): seed",
    )
    hub.issues[(REPO, 590)] = {
        "number": 590,
        "state": "open",
        "locked": False,
        "body": "",
        "title": "Wait for upstream",
    }
    hub.issues[UPSTREAM] = {"number": 1, "state": "open", "pull_request": {}}
    hub.issues[OTHER] = {"number": 2, "state": "open", "state_reason": None}
    hub.pulls[UPSTREAM] = {
        "number": 1,
        "state": "open",
        "merged": False,
        "merge_commit_sha": None,
        "head": {"sha": "b" * 40, "ref": "x"},
    }

    async def front(request: web.Request) -> web.StreamResponse:
        host = request.host.split(":")[0]
        if host == "github.com":
            return await git_backend(request, hub, state / "git")
        if host in HOSTS:
            return await hub.handle(
                request.clone(rel_url=f"/{HOSTS[host]}{request.raw_path}")
            )
        # Any other name (the proxy's allowlisted API host, evil.example).
        return web.Response(text="ok")

    async def ctl(request: web.Request) -> web.Response:
        action = request.match_info["action"]
        body = await request.json() if request.can_read_body else {}
        if action == "upstream-merged":
            hub.issues[UPSTREAM]["state"] = "closed"
            hub.pulls[UPSTREAM] |= {
                "state": "closed",
                "merged": True,
                "merge_commit_sha": "a" * 40,
            }
        elif action == "ci-green":
            run_id = next(hub.ids)
            hub.runs.append(
                {
                    "id": run_id,
                    "run_number": run_id,
                    "run_attempt": 1,
                    "status": "completed",
                    "conclusion": "success",
                    "head_sha": body["sha"],
                    "head_branch": body["branch"],
                    "head_repository": {"full_name": REPO},
                    "event": "pull_request",
                    "path": ".github/workflows/pr-build.yml",
                }
            )
            hub.jobs[run_id] = [
                {"id": 1, "name": "repo-lint", "conclusion": "success", "steps": []}
            ]
        elif action == "merge":
            pr = hub.pulls[(REPO, body["number"])]
            remote.git("fetch", "-q", "origin")
            remote.git("checkout", "-q", "-B", "master", "origin/master")
            remote.git("merge", "-q", "--ff-only", f"origin/{pr['head']['ref']}")
            remote.git("push", "-q", "origin", "master")
            pr |= {
                "state": "closed",
                "merged": True,
                "merged_at": "2026-12-06T00:00:00Z",
            }
        elif action != "state":
            raise web.HTTPNotFound()
        pulls = hub.our_pulls()
        return web.json_response(
            {
                "pulls": pulls,
                "comments": list(hub.comments.values()),
                "branch_pushes": {
                    p["head"]["ref"]: len(
                        remote.q(
                            "reflog",
                            "show",
                            "--format=%H",
                            f"refs/heads/{p['head']['ref']}",
                        ).splitlines()
                    )
                    for p in pulls
                },
                "commits": {
                    p["number"]: commits(remote, p["head"]["ref"])
                    for p in pulls
                    if p["state"] == "open"
                },
                "branches": remote.q(
                    "for-each-ref", "--format=%(refname:short)", "refs/heads/"
                ).split(),
                "master_tag_file": remote.show("master", TAG_FILE),
                "tracking_issue": hub.issues[(REPO, 590)],
            }
        )

    tls = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
    tls.load_cert_chain(os.environ["FAKEGH_CERT"], os.environ["FAKEGH_KEY"])
    public = web.Application()
    public.router.add_route("*", "/{tail:.*}", front)
    control = web.Application()
    control.router.add_route("*", "/ctl/{action}", ctl)
    for app, host, port, context in (
        (public, "0.0.0.0", 443, tls),
        (control, "127.0.0.1", 8080, None),
    ):
        runner = web.AppRunner(app)
        await runner.setup()
        await web.TCPSite(runner, host, port, ssl_context=context).start()
    await asyncio.Event().wait()


asyncio.run(main())
