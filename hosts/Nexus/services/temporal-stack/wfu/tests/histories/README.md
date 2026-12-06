# Workflow history fixtures

Replayed by `tests/workflow/test_wf_replay.py` (V01-V03). **Append-only**:
`MANIFEST.sha256` pins every file, and V04 fails when a listed file changes
or disappears, or a file is not listed. A workflow change that breaks replay
needs `workflow.patched()`, not new fixtures in place of old ones; a new
scenario adds a new directory and appends its lines to the manifest.

Each directory is named after the commit of `src/wfu/workflows.py` the
histories were recorded with. Every run of a continue-as-new chain is one
file, `<test>-run<N>.json`.

| directory | source | timing profile |
|---|---|---|
| `8127428/` | TS2 (temporal-cli 1.10.1), `WFU_EXPORT_HISTORIES` set, tests `C01`, `A04`, `G10`, `P11`, `U08`, `U14`, `Z03` | `wfu.timing` defaults; `U14` sets `CLAUDE_EDIT_HEARTBEAT` and `PUSH_HEARTBEAT` to 2s |

Still to add (design F2): one history exported from the real Nexus namespace
after go-live.
