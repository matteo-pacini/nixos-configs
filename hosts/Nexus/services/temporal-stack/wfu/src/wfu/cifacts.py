"""pr-build classification and structured CI facts (design §4.4).

Facts carry no free text from logs: job and step names come from the run's
metadata (our workflow file), locations must name a file of the repo at the
run's head, names must occur in our diff, and lint messages are fixed
templates chosen by pattern.
"""

import re
from typing import Any

from temporalio.exceptions import ApplicationError

from wfu import errors, github, push, repo, tags
from wfu.models import CiErrorClass, CiFacts, CiFailure, LintFact, TagKey

PR_BUILD = ".github/workflows/pr-build.yml"


def is_pr_build(run: dict[str, Any]) -> bool:
    """A run of pr-build.yml (``path`` may carry an ``@ref`` suffix)."""
    return str(run.get("path", "")).split("@", 1)[0] == PR_BUILD


def is_ours(run: dict[str, Any], key: TagKey) -> bool:
    """A pr-build run of the key's branch in our repository: a fork PR on
    the same SHA (or a same-named fork branch) is someone else's run."""
    repo_name = ((run.get("head_repository") or {}).get("full_name") or "").lower()
    return (
        is_pr_build(run)
        and run.get("head_branch") == key.branch
        and repo_name == github.repo().lower()
    )


JOB_CLASSES = {
    "eval": CiErrorClass.EVAL,
    "repo-lint": CiErrorClass.LINT,
    "herdr-tests": CiErrorClass.TEST,
    "brightfalls-tests": CiErrorClass.TEST,
    "nexus-temporal-tests": CiErrorClass.TEST,
    "wfu-tests": CiErrorClass.TEST,
    "nexus-temporal-changes": CiErrorClass.EVAL,
    "pr-build": CiErrorClass.BUILD,
}
"""pr-build.yml job ids; a job's display name is the id, or ``id (matrix…)``."""
INFRA_JOBS = ("pr-diff-comment",)
"""pr-build.yml jobs whose failure says nothing about the patch. With
JOB_CLASSES they cover every job of pr-build.yml."""
INFRA_STEPS = (
    "Checkout",
    "Install Nix",
    "Allow unprivileged user namespaces",
    "Enable KVM",
    "Connect to tailnet",
    "Route attic cache over the tailnet",
    "Configure Attic cache",
    "Fetch Aurora's prebuilt outputs",
    "Select Attic token",
    "Assert a bot run pushed nothing",
)
"""pr-build.yml step names whose failure is infrastructure, not the patch."""
INFRA_ACTIONS = ("wimpysworld/nothing-but-nix",)
"""Unnamed ``uses:`` steps, displayed as ``Run <action>@<version>``."""
GENERATED_STEPS = ("Set up job", "Complete job")
FAILED = ("failure", "timed_out")
TRANSIENT_RE = re.compile(
    r"error sending request for url|Gateway Time-?out|Bad Gateway|Service Unavailable|"
    r"\b(HTTP( error)?|status( code)?|returned error|response code):? 50[234]\b|"
    r"Connection (reset|refused|timed out)|Could not resolve host|No space left on device|"
    r"lost communication with the server|received a shutdown signal"
)
"""Infrastructure failures, searched in ``failure_tail`` only: a bare
"504" also counts derivations."""
TAIL_LINES = 40
_PRINTABLE = re.compile(r"[A-Za-z0-9 ._,()'/+-]{1,120}")
_FACT_LOCATION = re.compile(r"[A-Za-z0-9_./+-]{1,200}(:\d{1,6}){0,2}|PR body")
_TIMESTAMP = re.compile(r"^\ufeff?\S+Z ", re.M)
_ESCAPES = re.compile(
    r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07]*\x07|[\x00-\x08\x0b-\x1f\x7f]"
)
_LOCATION = re.compile(
    r"([A-Za-z0-9_+-][A-Za-z0-9_./+-]*\.[a-z]{1,4}):(\d{1,6}):(\d{1,4})"
)
_QUOTED = re.compile(r"['\u2018\"]([A-Za-z_][A-Za-z0-9_'-]{1,39})['\u2019\"]")
_EXIT = re.compile(r"##\[error\]Process completed with exit code (\d+)\.")
_IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_'-]{1,39}")
MAX_NAMES = 10


def _job_id(name: str) -> str:
    return name.split(" (", 1)[0]


def is_infra_step(name: str) -> bool:
    if name in GENERATED_STEPS:
        return True
    # GitHub's post-run steps are named "Post <step>".
    if name.startswith("Post ") and is_infra_step(name.removeprefix("Post ")):
        return True
    return name in INFRA_STEPS or any(
        name.startswith(f"Run {a}@") for a in INFRA_ACTIONS
    )


def failed_steps(job: dict[str, Any]) -> list[dict[str, Any]]:
    return [s for s in job.get("steps") or [] if s.get("conclusion") in FAILED]


def is_infra_job(job: dict[str, Any]) -> bool:
    """A failed job of INFRA_JOBS, or one whose failed steps are all
    infrastructure steps."""
    if _job_id(job.get("name", "")) in INFRA_JOBS:
        return True
    steps = failed_steps(job)
    return bool(steps) and all(is_infra_step(s.get("name", "")) for s in steps)


def clean_log(text: str) -> str:
    return _ESCAPES.sub("", _TIMESTAMP.sub("", text))


def _name(s: Any) -> str:
    return s if isinstance(s, str) and _PRINTABLE.fullmatch(s) else "?"


async def tracked_files(head: str) -> set[str]:
    """Every path tracked at ``head``, from one git call."""
    out = await repo.git("ls-tree", "-r", "-z", "--name-only", head)
    return set(out.decode(errors="surrogateescape").split("\0"))


def _location(log: str, files: set[str]) -> str | None:
    for m in _LOCATION.finditer(log):
        path = m[1]
        # Store paths and runner checkouts prefix the repo path.
        for candidate in (path, re.sub(r"^.*?-source/", "", path)):
            if candidate in files:
                return f"{candidate}:{m[2]}:{m[3]}"
    return None


# `nix build -L` prefixes builder output with "<drv>> ", and Nix's "last
# log lines" excerpt with spaces and "> "; nixfmt names files "./path".
_PREFIX = r"^(?:[\w.-]+> |\s+> )?(?:\./)?"
_LINT = (
    (
        re.compile(_PREFIX + r"(?P<path>[\w./+-]+):(?P<line>\d+): malformed tag", re.M),
        "repo-lint",
        tags.MALFORMED,
    ),
    (
        re.compile(
            _PREFIX + r"(?P<path>[\w./+-]+):(?P<line>\d+): tag in a patch file", re.M
        ),
        "repo-lint",
        tags.IN_PATCH,
    ),
    (
        re.compile(_PREFIX + r"(?P<path>[\w./+-]+\.nix): not formatted", re.M),
        "nixfmt",
        push.NOT_FORMATTED,
    ),
    (
        re.compile(_PREFIX + r"[0-9a-f]{12}: subject is not", re.M),
        "commits.sh",
        push.BAD_SUBJECT,
    ),
    (
        re.compile(_PREFIX + r"(?:[0-9a-f]{12}|PR body): closing keyword", re.M),
        "commits.sh",
        push.FOREIGN_CLOSE,
    ),
)


def sanitize(facts: CiFacts) -> CiFacts:
    """``facts`` from an untrusted source (workflow state) cut down to what
    core itself produces: known lint tools and messages, plain names,
    path-shaped locations and identifier names."""

    def location(loc: str | None) -> str | None:
        return loc if loc and _FACT_LOCATION.fullmatch(loc) else None

    failures = [
        CiFailure(
            job=_name(f.job),
            step=_name(f.step),
            error_class=CiErrorClass(f.error_class),
            exit_code=f.exit_code if isinstance(f.exit_code, int) else None,
            location=location(f.location),
            names=[n for n in f.names if _IDENT.fullmatch(n)][:MAX_NAMES],
        )
        for f in facts.failures
    ]
    lint = [
        LintFact(f.tool, f.message, location(f.location))
        for f in facts.lint
        if f.tool in push.LINT_TOOLS and f.message in push.LINT_MESSAGES
    ]
    return CiFacts(failures, lint, bool(facts.degraded))


def lint_facts(log: str, files: set[str]) -> list[LintFact]:
    """Findings of repo-lint, nixfmt and commits.sh in a cleaned log, as
    fixed messages; a finding naming a path not in ``files`` is dropped."""
    out = []
    for pattern, tool, message in _LINT:
        for m in pattern.finditer(log):
            path, line = m.groupdict().get("path"), m.groupdict().get("line")
            if path is not None and path not in files:
                continue
            loc = None if path is None else f"{path}:{line}" if line else path
            out.append(LintFact(tool, message, loc))
    return out


def failure_tail(log: str) -> str:
    """The TAIL_LINES lines before the last ``Process completed`` error:
    the end of the failed step's output, without the post-job cleanup."""
    lines = log.splitlines()
    ends = [i for i, line in enumerate(lines) if _EXIT.search(line)]
    end = ends[-1] if ends else len(lines)
    return "\n".join(lines[max(0, end - TAIL_LINES) : end])


def classify(job: dict[str, Any], step: str, log: str) -> CiErrorClass:
    if job.get("conclusion") == "timed_out":
        return CiErrorClass.TIMEOUT
    if (
        _job_id(job.get("name", "")) in INFRA_JOBS
        or is_infra_step(step)
        or TRANSIENT_RE.search(failure_tail(log))
    ):
        return CiErrorClass.INFRA
    return JOB_CLASSES.get(_job_id(job.get("name", "")), CiErrorClass.UNKNOWN)


async def _job_log(job_id: int) -> str | None:
    try:
        resp = await github.api(
            "GET", f"/repos/{github.repo()}/actions/jobs/{job_id}/logs", github.CI
        )
    except ApplicationError as e:
        if e.type != errors.GITHUB_TRANSIENT:
            raise
        return None
    if resp.status != 200:
        return None
    return clean_log(resp.body.decode("utf-8", errors="replace"))


async def _diff_idents(head: str) -> set[str]:
    base = (await repo.git("merge-base", repo.MASTER, head)).decode().strip()
    diff = (
        await repo.git("diff", "--no-ext-diff", "--no-textconv", "-U0", base, head)
    ).decode(errors="replace")
    words: set[str] = set()
    for line in diff.splitlines():
        if line[:1] in "+-" and not line.startswith(("+++", "---")):
            words.update(_IDENT.findall(line))
    return words


async def fetch_facts(key: TagKey, run_id: int, run_attempt: int | None) -> CiFacts:
    """Facts of a red pr-build run of the key's branch; ``run_attempt`` None
    means the run's latest attempt. A run of another workflow or branch, or
    missing logs, give degraded (possibly empty) facts, never an error."""
    resp = await github.api(
        "GET", f"/repos/{github.repo()}/actions/runs/{int(run_id)}", github.CI
    )
    if resp.status == 404:
        return CiFacts(degraded=True)
    run = resp.check().json()
    if not is_ours(run, key):
        return CiFacts(degraded=True)
    head = run["head_sha"]
    attempt = int(run_attempt or run.get("run_attempt") or 1)
    jobs = (
        (
            await github.api(
                "GET",
                f"/repos/{github.repo()}/actions/runs/{int(run_id)}/attempts/{attempt}/jobs?per_page=100",
                github.CI,
            )
        )
        .check()
        .json()["jobs"]
    )
    failed = [j for j in jobs if j.get("conclusion") in FAILED]
    logs = {j["id"]: await _job_log(j["id"]) for j in failed}
    async with repo.locked():
        await repo.fetch()
        if not await repo.exists(head):
            return CiFacts(degraded=True)
        idents = await _diff_idents(head)
        files = await tracked_files(head)
        failures: list[CiFailure] = []
        lint: list[LintFact] = []
        degraded = False
        for job in failed:
            log = logs[job["id"]]
            if log is None:
                degraded, log = True, ""
            exits = _EXIT.findall(log)
            names = sorted({m for m in _QUOTED.findall(log) if m in idents})[:MAX_NAMES]
            location = _location(log, files)
            for step in failed_steps(job) or [{"name": ""}]:
                failures.append(
                    CiFailure(
                        job=_name(job.get("name")),
                        step=_name(step.get("name")) if step.get("name") else "?",
                        error_class=classify(job, step.get("name", ""), log),
                        exit_code=int(exits[-1]) if exits else None,
                        location=location,
                        names=names,
                    )
                )
            if JOB_CLASSES.get(_job_id(job.get("name", ""))) == CiErrorClass.LINT:
                lint += lint_facts(log, files)
    return CiFacts(failures, lint, degraded)
