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
`<test>-<tail of the chain's first run id>-run<N>.json`. A directory's
`profiles.json` lists the `wfu.timing` overrides its source tests ran with
(seconds for durations); V01 replays each fixture under its profile (design
F7), and the manifest pins it too.

| directory | source | timing profile |
|---|---|---|
| `8f75f08/` | TS2 (temporal-cli 1.10.1), `WFU_EXPORT_HISTORIES` set, tests `C01`, `A04` (eight dead-token retries), `G10` ×2, `P11` (three lint fails), `U08` ×2, `U14` ×2 (each: the cancelled chain and the restarted one), `Z03` ×2 (restart from a real park; draft PR without a record), `N01` (WAITING over several 12h polls), `N03` (AUTH_PARKED, then a NEEDS_HUMAN loop without a PR over several 6h polls), `N05` (AWAIT_REVIEW past the interval switch) | `wfu.timing` defaults, except: `U14` sets `CLAUDE_EDIT_HEARTBEAT` and `PUSH_HEARTBEAT` to 2s; `N01`, `N03`, `N05` set `CAN_TEST_ITERATIONS` (2, 1, 2); `N05` sets `AWAIT_REVIEW_POLL` 12h, `AWAIT_REVIEW_FAST_FOR` 2d, `AWAIT_REVIEW_SLOW_POLL` 1d |
| `839db9b/` | TS2, `WFU_EXPORT_HISTORIES` set, test `C02`: WAITING over 30 days, each run (about 20 polls) ended by the server's continue-as-new suggestion (`limit.historyCount.suggestContinueAsNew` lowered on the test server), then the whole path to DONE: production's continue-as-new shape | `wfu.timing` defaults |

Before the first merge, fixtures were replaced twice (a pre-release exception
to the rule above): `8127428/` by `56f664b/` after the review fixes (its
`Z03` history no longer replayed), and `56f664b/` by `8f75f08/` after the
skeptic fixes (its `U08` history no longer replayed: a gone key with a PR now
reads `pr_state` first).

Still to add (design F2): one history exported from the real Nexus namespace
after go-live.
