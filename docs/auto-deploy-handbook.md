# Auto-deploy handbook

Merges to `master` reach the machines without anyone running `nixos-rebuild` or `darwin-rebuild`. Each enrolled host runs [comin](https://github.com/nlewo/comin), which polls this (public) repository and deploys its own configuration.

## How it works

```
PR merged ─► master ─► build.yml builds all 6 configs, pushes closures to atticus
                                 │ all green
                                 ▼
                        deploy job: git push $GITHUB_SHA → refs/heads/deploy
                                 │
       ┌───────────────┬─────────┴─────┬───────────────┬───────────────┬───────────────┐
       ▼               ▼               ▼               ▼               ▼               ▼
     Nexus      BrightFalls    NightSprings   CauldronLake     WorkLaptop   NightSprings-NixOS   (each runs comin)
   poll every 60 s, evaluate own config, substitute from atticus, activate
   (NightSprings-NixOS polls only on AC; on battery only on `comin fetch`, below)
```

- Hosts track the **`deploy`** branch, never `master`. `deploy` only moves after every matrix entry in `.github/workflows/build.yml` is green, so a host only deploys a commit whose closure is already in atticus. A failed build anywhere holds back every host.
- The deploy job uses a plain `git push`, which is fast-forward only. A slower, older run finishing last is rejected instead of rolling hosts back. If `master` is ever rewritten, the job fails and `deploy` must be moved by hand.
- comin is pinned to a release tag in `flake.nix` (`comin.url`), so the weekly flake update cannot pull in an unreleased comin. A broken comin cannot deploy its own fix; that has to be done with a manual rebuild.

## Per-host behaviour

| Host | Operation | Confirmed | When it takes effect | Notifications |
|---|---|---|---|---|
| Nexus | `boot` | yes | As the mode says (below); a staged one at the next reboot, which is always manual | None |
| BrightFalls | `boot` | yes | As the mode says (below) | Desktop: reboot required |
| NightSprings | `switch` | yes | As the mode says (below); Darwin has no `boot` | None |
| CauldronLake | `boot` | no | Next reboot. A merge made while it is off or asleep is staged once it is back online. | Desktop: reboot required |
| WorkLaptop | `switch` | yes | As the mode says (below); Darwin has no `boot` | None |
| NightSprings-NixOS | `boot` | yes | Fetched while on AC (`pollWhile`, below), on battery only after `comin fetch` on the host; then as the mode says | None |

NightSprings-NixOS is in `build.yml` (built on an `ubuntu-24.04-arm` runner), so atticus holds its closure at a `deploy` commit: after a fetch its comin substitutes it from atticus instead of building on the Mac.

On the Macs, comin also points `/nix/var/nix/profiles/system` at each system it switches to, before activating it (since comin v0.15.0, nlewo/comin#232). nix-darwin's `org.nixos.activate-system` daemon re-applies `/etc` and `/run/current-system` from that profile at boot and whenever activation reloads it, which it does when the daemon's launchd plist has changed. Without that, a reboot, or such a reload, brings back the system of the last `darwin-rebuild switch`. A `testing-<Host>` deployment (`test`) does not set the profile, so the next reboot returns to the last switched system, and so can such a reload.

If the profile lags behind the running system (a deployment made by a comin that did not set it, such as one before v0.15.0), run this once on the Mac:

```bash
sudo nix-env --profile /nix/var/nix/profiles/system --set "$(readlink -f /run/current-system)"
sudo launchctl kickstart -k system/org.nixos.activate-system   # re-applies /etc from the profile
```

Deploys send no messages: the herdr Deploy panel shows each host's state (held, staged, reboot pending, failed). Elsewhere, `comin status` on the host.

### Confirmed deployments

With `custom.autoDeploy.confirm`, comin fetches and builds each new `deploy` commit (from atticus), then holds it: `comin status` shows a deploy confirmation waiting. Nothing is activated until `comin-deploy` releases it. This also holds `testing-<Host>` pushes.

```bash
comin-deploy boot       # stage the held generation for the next boot (NixOS only)
comin-deploy switch     # make the newest system live: the held generation, or with
                        # nothing held, the one staged for boot. On NixOS it is staged
                        # with boot first, then comin resubmits it with switch
comin-deploy mode       # print the mode
comin-deploy mode boot  # manual | boot | switch (Darwin: manual | switch)
```

If the new system changes a switch-inhibitor, comin stages it for boot instead of switching; `comin-deploy` reports that and never forces it. Every comin call has a timeout and survives comin restarting itself, which it does after a deployment that changes its own unit.

The mode (`/var/lib/comin-deploy/mode`, writable by `wheel` / `admin`) decides what happens without anyone: `manual` (the default, also when the file is missing) waits; `boot` and `switch` are released that way by `comin-deploy auto`, which a timer (systemd on NixOS, launchd on Darwin, log in `/var/log/comin-deploy.log`) runs every minute. In every mode, `auto` also releases a held system that equals the staged one: comin holds commits that leave a host alone, and the same commit again after a restart. No sudo is needed for members of the group that owns comin's socket (`users` on NixOS, `admin` on Darwin): the root daemon does the activation.

The herdr Deploy panel shows a held host as **pending**. Right-click its row for Switch now (asks first), Schedule for next boot (both hidden while comin is busy or suspended), Check diff (`dix diff` of `/run/current-system` against the newest system comin has for the host, held, built or staged; any enrolled host) and the three modes. A host with a boot deployment that is not running yet also gets Switch now. After a live switch that changed the kernel, the row shows **Reboot (kernel)**.

### Polling only while a unit runs, or never

With `custom.autoDeploy.pollWhile = "<unit>"` (NixOS only), comin's own poller is off and `comin-poll.timer` runs `comin fetch` every 60 s, first as soon as it starts, only while that unit is active (the timer is `WantedBy=` and `PartOf=` it, and `WantedBy=timers.target` with `Requisite=` on it, so a switch that adds the timer while the unit already runs starts it). NightSprings-NixOS sets it to `power-ac.service`, which its udev rules start on AC and stop on battery (`hosts/NightSprings-NixOS/power.nix`), so it polls on AC, from boot or from plugging in, and never on battery. comin's poller can't do this itself: its poll job is set up once at startup and nothing pauses it, and `comin suspend` stops builds and deploys, not fetches. The fleet panel reads the timer: a host behind `deploy` with the timer stopped reads `not polling on battery` instead of `has not fetched … yet`. `pollWhile` requires `poll` (the default).

Unplugging during a fetch, evaluation or build lets it finish; only new fetches stop. The commit is one CI built for this host and pushed to atticus, so the build is mostly a download, not CPU. Stopping it would take `comin suspend`, which also blocks `comin-deploy` from releasing a held system and has to be undone on AC; aborting it would throw the download away and redo it at the next plug-in.

With `custom.autoDeploy.poll = false` (NixOS only), comin never polls: it fetches, evaluates and builds only when someone runs `comin fetch` on the host (no sudo; it talks to comin's socket). Nothing happens at boot or when comin restarts. With `pollWhile`, `comin fetch` works the same way while the unit is stopped. With `confirm` the built system is then held as above, for `comin-deploy` or the panel to release.


`boot` means services, secrets (agenix decrypts at activation) and Home Manager changes all wait for the reboot. Kernel, NVIDIA module and userspace driver always change together, which is why Linux hosts use it.

## Day-to-day

```bash
# What comin has fetched, built and deployed, and whether a reboot is needed
comin status

# Confirmed hosts: release what comin is holding
comin-deploy switch

# Nexus: apply a staged deployment
sudo systemctl reboot

# Logs
journalctl -u comin -f            # NixOS
tail -f /var/log/comin.log        # Darwin
```

**Trying a change on one host without merging:** push it to `testing-<Host>` (for example `testing-Nexus`). comin deploys it with `test`, so it is live until the next reboot and never becomes the boot default. Then merge it to `master` as usual and delete the branch.

**Macs: is /etc current?** `readlink -f /nix/var/nix/profiles/system` and `readlink -f /run/current-system` should print the same path, and `readlink /etc/static` should equal `readlink -f /run/current-system/etc`. If not: `sudo nix-env --profile /nix/var/nix/profiles/system --set "$(readlink -f /run/current-system)"`, then `sudo launchctl kickstart -k system/org.nixos.activate-system`.

**Macs: comin has no socket.** If `/var/log/comin.log` says `GRPC server didn't start`, `comin status` and `comin-deploy` cannot reach comin, so it cannot release its own fix. Once the fix is on `deploy`, run this once on the Mac: `sudo darwin-rebuild switch --flake github:matteo-pacini/nixos-configs/deploy#<Host>`.

**Manual rebuilds** still work, but `deploy` is the source of truth: the next commit comin deploys replaces whatever was activated by hand.

**Rolling back:** previous generations stay in the boot menu. comin keeps the last 3 boot entries it created, plus the booted generation, under the `comin` profile (`/nix/var/nix/profiles/system-profiles/comin`). On Nexus this needs the BMC console. On the Macs, `sudo darwin-rebuild --rollback` steps back through the `system` profile, which comin moves on every switch.

## Enrolling a host

1. Enable the module in `hosts/<Host>/default.nix`:
   ```nix
   custom.autoDeploy = {
     enable = true;
     confirm = true; # hold each commit for comin-deploy / the herdr panel
   };
   ```
   Darwin hosts also need `services.comin.hostname = "<Host>";`, because `networking.hostName` is unset there and comin uses it to pick `darwinConfigurations.<Host>`.
2. The first activation has to be manual (`nixos-rebuild` / `darwin-rebuild switch`); comin takes over from then on.

## Files

| What | Where |
|---|---|
| NixOS module (`custom.autoDeploy`) | `modules/nixos/auto-deploy.nix` |
| Darwin module | `modules/darwin/auto-deploy.nix` |
| `comin-deploy` (confirmed deployments, modes) | `modules/shared/comin-deploy.nix` |
| CI gate (`deploy` job) | `.github/workflows/build.yml` |
