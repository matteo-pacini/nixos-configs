"""WaitForUpstream variants for the versioning rows. Each is registered under
the real workflow name in place of the real class."""

from temporalio import workflow

from wfu import api
from wfu.models import Phase, TagKey, WfuState
from wfu.workflows import WaitForUpstream


@workflow.defn(name=api.WAIT_FOR_UPSTREAM)
class Reordered(WaitForUpstream):
    """WAITING checks the condition before scanning master, without a
    patch: replaying an older history must fail."""

    @workflow.run
    async def run(self, key: TagKey, carried: WfuState | None = None) -> Phase:
        return await super().run(key, carried)

    async def _waiting(self) -> None:
        await self._check()
        await super()._waiting()


@workflow.defn(name=api.WAIT_FOR_UPSTREAM)
class Patched(WaitForUpstream):
    """The same change behind ``workflow.patched``."""

    @workflow.run
    async def run(self, key: TagKey, carried: WfuState | None = None) -> Phase:
        return await super().run(key, carried)

    async def _waiting(self) -> None:
        if workflow.patched("v03-check-first"):
            await self._check()
        await super()._waiting()
