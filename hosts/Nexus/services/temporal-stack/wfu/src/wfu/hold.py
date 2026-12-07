"""The hold switch: ``WFU_HOLD_BEFORE_EDIT`` in the worker's environment.

Read by the ``hold_before_edit`` activity, the workflow's early exit, and by
claude_edit, push_branch and open_or_update_pr themselves, since an answer
that travels through Temporal can be forged.
"""

import os

from temporalio.exceptions import ApplicationError

from wfu import errors


def held() -> bool:
    """True unless the switch is exactly ``"0"``: unset or garbled holds."""
    return os.environ.get("WFU_HOLD_BEFORE_EDIT") != "0"


def refuse_if_held(*details: object) -> None:
    """Raise non-retryable ``HeldBeforeEdit`` with ``details`` when held."""
    if held():
        raise ApplicationError(
            "held before edit",
            *details,
            type=errors.HELD_BEFORE_EDIT,
            non_retryable=True,
        )
