# Workflow history fixtures

Replayed by `tests/workflow/test_wf_replay.py` (V01-V03). **Append-only** from
the branch's first merge to master: `MANIFEST.sha256` pins every file, and
V04 fails when a listed file changes or disappears, or a file is not listed.
A workflow change that breaks replay needs `workflow.patched()`, not new
fixtures in place of old ones; a new scenario adds a new directory and
appends its lines to the manifest.

Each directory is named after the commit of `src/wfu/workflows.py` the
histories were recorded with; a later logic change to `workflows.py` records
into a new directory. Every run of a continue-as-new chain is one file,
`<test>-<tail of the chain's first run id>-run<N>.json`.

| directory | source | timing profile |
|---|---|---|
| `56f664b/` | TS2 (temporal-cli 1.10.1), `WFU_EXPORT_HISTORIES` set, tests `C01`, `A04`, `G10` ×2, `P11` (three lint fails), `U08` ×2, `U14` ×2 (each: the cancelled chain and the restarted one), `Z03` (the restarted run) | `wfu.timing` defaults; `U14` sets `CLAUDE_EDIT_HEARTBEAT` and `PUSH_HEARTBEAT` to 2s |

Before the first merge, `8127428/` was replaced by `56f664b/`: the review
fixes changed PREPARE's adoption of a parked PR, so its `Z03` history no longer
replayed (a pre-release exception to the rule above).

Still to add (design F2): one history exported from the real Nexus namespace
after go-live.
