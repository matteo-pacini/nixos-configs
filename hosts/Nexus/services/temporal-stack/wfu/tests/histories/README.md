# Workflow history fixtures

Replayed by `tests/workflow/test_wf_replay.py`: V01 replays every file under
`wfu.timing`'s defaults, V02 and V03 use the WAITING run, and V04 fails unless
the files between them show every item in its `ITEMS` (the table below).

The files are a small set recorded from the current `workflows.py`, not an
archive. The directory is named after the commit of `src/wfu/workflows.py`
they were recorded with; each file is one run of a continue-as-new chain,
`<test>-<tail of the chain's first run id>-run<N>.json`.

## When the workflow changes

A change that still replays these files needs nothing here. A change that
breaks replay is not made compatible with `workflow.patched()`: on deploy,
terminate the running WaitForUpstream workflows and let Reconcile start them
again; each restart re-derives its state from GitHub (the key's PR, its marker
log and its bot branch) and the key's record on tracking issue #590. Then
record a new set from the new code and replace this directory.

A restart re-derives in PREPARE, after WAITING finds the condition met. What
only the terminated run held is lost:

- Attempt and session counts of a key with neither a PR nor a record (EDIT,
  PUSH or FINAL before the first PR, or after attempts that failed without
  one) start again from zero, and so do their caps.
- A final patch pushed before its draft PR opened is adopted as a ready PR at
  attempt 1, not parked ATTEMPTS_EXHAUSTED.
- A Claude session in flight is cancelled and never counted; an edited patch
  not yet pushed is lost, and the next attempt runs Claude again.
- A park or hold whose record was not yet written (a failed write the run
  was retrying) is lost with its counts.
- A key whose tag is no longer on master is not started again: a
  KEY_GONE_PR_OPEN park's PR is left open, unwatched.

## Recording a new set

From this package's directory, run the source tests one at a time (xdist's
group suffix would end up in the file names), then keep the runs in the table:

```bash
nix develop ../../../../..#checks.x86_64-linux.wfu-tests --command \
  env HOME="$(mktemp -d)" WFU_EXPORT_HISTORIES=/path/to/out \
  pytest -p no:cacheprovider -n 0 <test node ids>
```

A source test must not change `wfu.timing` values the workflow code reads
(such as `CAN_TEST_ITERATIONS`): V01 replays under the defaults.

| file (in `2fb2efd/`) | source test (temporal-cli 1.10.1) | items shown |
|---|---|---|
| `test_R03_worker_crash_edit-…-run0` | `test_wf_restart.py::test_R03_worker_crash_edit` | WAITING -> PREPARE (condition met); V02/V03's WAITING run |
| `test_R03_worker_crash_edit-…-run1` | same | PREPARE -> EDIT |
| `test_R03_worker_crash_edit-…-run2` | same | EDIT -> PUSH; worker crash mid-activity, resumed (`claude_edit` completes on attempt 2) |
| `test_R03_worker_crash_edit-…-run3` | same | PUSH -> WAIT_CI |
| `test_R03_worker_crash_edit-…-run4` | same | WAIT_CI green -> AWAIT_REVIEW |
| `test_R03_worker_crash_edit-…-run5` | same | AWAIT_REVIEW -> DONE |
| `test_H02_release_proceeds_with_counts-…-run2` | `test_wf_hold.py::test_H02_release_proceeds_with_counts` | HELD -> released (to PREPARE) |
| `test_X02_red_then_fixed-…-run4` | `test_wf_ci.py::test_X02_red_then_fixed` | WAIT_CI red -> EDIT (next attempt) |
| `test_U11_close_in_await_review-…-run5` | `test_wf_user.py::test_U11_close_in_await_review` | AWAIT_REVIEW -> REJECTED |
| `test_U12_non_bot_commit_in_await_review-…-run5` | `test_wf_user.py::test_U12_non_bot_commit_in_await_review` | -> HUMAN_TOOK_OVER |
| `test_X03_red_three_times-…-run11` | `test_wf_ci.py::test_X03_red_three_times` | attempts exhausted -> NEEDS_HUMAN (FINAL with a PR) |
| `test_A03_weekly_limit_across_suggested_can-…-run2` | `test_wf_can_suggested.py::test_A03_weekly_limit_across_suggested_can` | continue-as-new within a phase, carrying its state (EDIT's usage-limit reset, on the server's suggestion) |
| `test_A03_weekly_limit_across_suggested_can-…-run3` | same | usage limit: the delayed retry (sleeps to the reset, then `claude_edit`) |
| `test_U14_ui_cancel-edit-…-run2` | `test_wf_user.py::test_U14_ui_cancel[edit]` | cancellation (with `claude_edit` in flight) |
