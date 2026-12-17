# Host updates

This guide covers how packages, the host baseline and Greengrass nucleus lite reach running edge devices, and what the administrator builds on the workstation for it. Everything except the `iotctl` commands runs on the administrator workstation. The `iotctl` release and device commands run on the management station and are described in the `management-station` branch's documentation; they are shown here only to complete the sequence.


Edge devices never start an update and never fetch a package. They have no package sources, Ubuntu's update timers are masked, and their only network peer is the management station, which passes traffic only to authorized AWS endpoints. Every change to a running device is pushed through AWS: service components in the service's Greengrass deployment, and the host itself in the Base deployment's root component, `com.ne2z.platform.HostUpdate`, which carries:

| Change | How |
|---|---|
| **Packages**: OS, libraries, programs; added, upgraded or removed | a **change set** built on the workstation: `workstation/hostupdate.sh build --snapshot 20261208T000000Z [--add PKG]... [--remove PKG]...` writes `changes-aarch64.zip` and `changes-x86_64.zip` into the component: the `.deb` files to add or upgrade, and the names of the packages to remove. Bump the component version, publish a Base release |
| **The host baseline**: netplan, udev/modprobe, firewall, sshd, the first-boot, jobs and rotation agents, the list of packages the baseline requires and purges | edit `edge/host-prep.sh` (bump `HOST_PREP_VERSION`), copy it into the component (`cp edge/host-prep.sh workstation/services/base/components/com.ne2z.platform.HostUpdate/`), bump the component version, publish a Base release. A package the baseline newly requires must also be added by a change set |
| **Greengrass nucleus lite** | pin the new `.deb` on the workstation (`workstation/image.sh pin-greengrass`), run `workstation/image.sh hostupdate-artifact`, bump the component version, publish a Base release. Nucleus lite cannot replace itself during a deployment, so the package is staged and installed at the next reboot |

### Package change sets

A device's **package state** is the sorted list of its installed packages and versions (leaving out nucleus lite), identified by its SHA-256. `iotctl device check` reports it as `packages_sha256`. The workstation keeps every state devices can be in, under the component's `states/` folder:
- each image build records its state: `workstation/image/build-image.sh` writes `build/image/<image>.dpkg-status`, and you record it with `workstation/hostupdate.sh states add <arm64|amd64> <file>`;
- each change set records the state it produces.

`hostupdate.sh plan` and `build` take each recorded state of each architecture and, in a private apt setup on the workstation, upgrade every package to the [Ubuntu snapshot](https://snapshot.ubuntu.com/) you name, install the `--add` packages and remove the `--remove` ones. apt checks Ubuntu's signatures and every package's hash. Then:
- **Removals are explicit.** If apt would remove anything you did not list (a package that depends on a removed one, say), it refuses and names it.
- **One result.** Every recorded state of an architecture must end up identical; if two would differ, use `--from <sha>` for one of them or retire the older one (`states retire`).
- **The baseline holds.** The result must contain every package `host-prep.sh` requires and none it purges.

`plan` prints what would change and writes nothing. `build` downloads the `.deb` files and writes, per architecture, `changes.lock` (the states it applies to, the resulting state, the removals and each `.deb`'s SHA-256), `to.list` (the resulting package list) and the `.deb` files. Commit the component, including `states/`.

```bash
workstation/hostupdate.sh plan  --snapshot 20261215T000000Z                       # security updates only
workstation/hostupdate.sh build --snapshot 20261215T000000Z --add jq --remove telnet
# bump ComponentVersion and the artifact URIs in .../com.ne2z.platform.HostUpdate/recipe.yaml, commit, update the station
# on the management station:
iotctl release prepare base b-2026-12 --component com.ne2z.platform.HostUpdate=1.0.1
iotctl release publish-release base b-2026-12
iotctl release deploy Base-Canary b-2026-12          # ◀ type Base-Canary:b-2026-12
iotctl device check  edge-rpi-1a2b3c4d               # packages_sha256 = host_update_packages_to; reboot_required?
iotctl device reboot edge-rpi-1a2b3c4d               # only if check reports reboot_required=yes
iotctl release verify-canary base b-2026-12 edge-rpi-1a2b3c4d
iotctl release deploy Base-Prod b-2026-12            # ◀ type Base-Prod:b-2026-12
```

**On the device**, HostUpdate:
1. checks the change set: only the files `changes.lock` lists, each with its SHA-256;
2. reads the device's package state. If it is already the resulting state there is nothing to do. If it is not one of the states the change set was built from (for example, a package was installed by hand in a shell session), it fails and changes nothing;
3. asks apt to simulate installing the needed `.deb` files and removing the listed packages, from the local files only. If the simulated result is not exactly the change set's state, it fails and changes nothing;
4. applies it, and checks the result;
5. runs `host-prep.sh apply` (which installs nothing itself), then stages a new nucleus lite package if its version differs.

It records the outcome in `/var/lib/iot-fleet-device/host-update.state`, which `iotctl device check` reports. A failure fails the Greengrass deployment. It never reboots: when the kernel, a library or nucleus lite needs one, `check` shows `reboot_required=yes`, and you reboot with `iotctl device reboot` when it suits you. Old kernels stay installed until a change set removes them (`--remove linux-image-<version>`).

**The Base production gate.** For a Base release, `verify-canary` also runs a `check` job on the canary. It requires the release applied with `result=ok`, the live package state equal to the change set's resulting state (and, for the current component version, to the station's own `changes-<arch>.zip`), no baseline drift, no pending reboot, the station's `host-prep.sh`, and no rolled-back nucleus lite. `deploy Base-Prod` then needs a verified canary for every architecture present in `Base-Prod`: a Pi and a NUC in production need a Pi canary and a NUC canary.

**Nucleus lite upgrade at boot.** `iot-staged-upgrade.service` runs after Greengrass starts. It installs the staged package, and if Greengrass does not reconnect within 5 minutes it reinstalls the previous one. `check` reports `nucleus_result` (`ok <version>` or `rolled-back <version>`). A rolled-back version is not staged again on that device. A new nucleus lite version that needs new libraries needs them added by a change set first.

### Host update recovery

Greengrass rollbacks never revert packages or baseline changes.

1. **A package broke a component:** build a change set that pins the previous version, at a snapshot that still has it: `workstation/hostupdate.sh build --snapshot <earlier time> --add <pkg>=<good version>`. Deploy it to the canary and verify before production. Hold production until then (`iotctl release cancel Base-Prod`).
2. **A baseline change broke the device:** revert `edge/host-prep.sh`, bump `HOST_PREP_VERSION` and the component version, and deploy that Base release to the canary.
3. **A device's package state is not covered** (`check` shows a `packages_sha256` no recorded state has, after hand changes in a shell): record its state, or reflash it. To record it, copy `/var/lib/dpkg/status` from a tunnel session, `states add` it on the workstation, and build a change set that covers it.
4. **The device does not come back, or the tunnel no longer connects:** the device has no console login with a password, by design.
   - Reflash it from the image and give it a new token.
   - Retire the old identity first: `iotctl retire <thing> --apply --confirm <thing> --skip-drain`.
5. **Stop the rollout:** `iotctl release cancel Base-Canary` (or `Base-Prod`). Production deployments are refused until a canary of each architecture × service has verified the release.
