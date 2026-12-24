# Release management

This document covers the platform software on the edge devices and how it reaches the fleet through AWS IoT Greengrass: the Base components, how a release is prepared and verified, and how it is staged through the rings. Operating-system packages, the host baseline and Greengrass nucleus lite also reach devices as Base releases carrying the HostUpdate component ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#host-updates)).

The lab ships no workload: the registry holds only Base, and every device runs only Base. To test a workload's lifecycle, register it as a service ([Extending the registry](#extending-the-registry)); it gets its own canary and production rings and releases, staged the same way.

Every command runs as `iotctl …` from your own account on the management station, and each one is audited.

## Key ideas

- **Greengrass nucleus lite:** the small agent on each device that receives software from AWS and runs it. It is installed from the image, not deployed.
- **Base:** the one entry in the registry (`mgt-station/services/base/`). It carries the platform components to every device and has two files and a folder:
  - `service.conf`: its name and components;
  - `deployment.template.json`: what a deployment looks like;
  - `mgt-station/services/base/components/`: its own components (HostUpdate).
- **Component:** one piece of software Greengrass manages, with a name and a version. A published component version never changes; a change means a new version.
- **Recipe:** the component's description (`mgt-station/services/base/components/<name>/recipe.yaml`): version, settings, files it needs (*artifacts*) and how to run it.
- **Artifact:** a file a component needs. Artifacts are uploaded to the fleet's artifact S3 bucket and downloaded by the devices.
- **Deployment:** an instruction from AWS to every device in a thing group: "run exactly these component versions, with these settings". A device that joins the group receives the group's current deployment automatically.
- **Ring:** a thing group used for staged deployments. `Base-Canary` holds a few devices that get every release first; `Base-Prod` is production.
- **Ring membership rules:**
  - Every device is in exactly one Base ring.
  - A ring can mix device types (Raspberry Pi and Intel NUC).
  - Enrollment sets the rings (`iotctl enroll approve <thing> --base … [--service …]`); `iotctl rings add` moves a device between canary and production, or to another service, later ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#change-a-devices-rings)).
- **Release manifest:** the record of one release (`releases/base/<name>.env`) holding the exact version of every component. The same manifest is deployed to the canary ring, checked, then deployed unchanged to production.

## What Base runs

`iotctl release services` lists the registry, its rings and components.

| Component | Source | Does |
|---|---|---|
| `aws.greengrass.SecureTunneling` | AWS | lets the management station open secure tunnels to the device. It is the path for interactive shells, so **every device must stay in a Base ring** |
| `aws.greengrass.SystemLogForwarder` | AWS | sends Greengrass logs to CloudWatch |
| `com.ne2z.platform.HostUpdate` | `mgt-station/services/base/components/` | runs as root: installs its package change set (`.deb` files to add or upgrade, packages to remove, built on the workstation), applies the host baseline (`host-prep.sh`), and stages a new nucleus lite package for the next boot. Devices never fetch packages themselves ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#host-updates)) |

Only Base may deploy AWS-provided `aws.greengrass.*` components, and only Base components (`com.ne2z.platform.*`) may run as root. The registry refuses anything else.

Greengrass nucleus lite itself is not a deployable component: it cannot replace itself during a deployment. The image installs the `.deb` pinned on the workstation ([DEVICE-SETUP.md](DEVICE-SETUP.md#1-pin-the-inputs-and-create-the-bundles-workstation)); afterwards HostUpdate carries a newly pinned `.deb` and installs it at the next reboot.

## How changes reach devices

| Change | Path |
|---|---|
| SecureTunneling or SystemLogForwarder versions | a Base release: `Base-Canary` → `Base-Prod`, this document |
| OS, library and program packages: added, upgraded or removed | a change set: `workstation/hostupdate.sh build` → a new HostUpdate version → Base release ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#package-change-sets)) |
| udev/modprobe, firewall, sshd, first-boot, jobs and rotation agents | `edge/host-prep.sh` → HostUpdate component → Base release ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#host-updates)) |
| Greengrass nucleus lite | `workstation/image.sh pin-greengrass` and `hostupdate-artifact` → a new HostUpdate version → Base release; installed at the next reboot |
| Management station key, CA and address | a new image; running devices: [DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#management-station-key-or-ca-change) |

---

## Your first release

Do this once, after [first-time setup](FIRST-TIME-SETUP.md). It can come before or after you enroll your first device ([DEVICE-SETUP.md](DEVICE-SETUP.md)); a device enrolled before any deployment exists simply waits for its ring's deployment.

HostUpdate needs its artifacts first, built on the workstation and committed ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#package-change-sets)): `workstation/image.sh hostupdate-artifact` (after `pin-greengrass`), `workstation/hostupdate.sh states add` for each image you built, and a first change set, `workstation/hostupdate.sh build --snapshot <recent time>`. Then, on the station:

```bash
iotctl release prepare base p1                 # pins the AWS components and HostUpdate
iotctl release publish-release base p1         # publishes HostUpdate
iotctl release render Base-Canary p1           # prints the deployment JSON (no AWS)
iotctl release deploy Base-Canary p1           # ◀ APPROVAL POINT
```

- **`prepare base <release>`** writes the release manifest `releases/base/<release>.env`.
  - HostUpdate defaults to its recipe's version.
  - AWS components default to the latest version in your region, looked up once.
  - Use `--component NAME=VERSION` to pin a different version.
  - Base has no settings: everything HostUpdate changes is in its artifacts.
- **`publish-release`** checks the recipes, uploads the artifacts, registers the component versions with Greengrass and waits until AWS reports them `DEPLOYABLE`. It refuses to run until HostUpdate's nucleus lite zips and change sets (`nucleus-<arch>.zip`, `changes-<arch>.zip`) exist.
- **`render`** prints exactly what will be deployed, without calling AWS. A copy is kept in the station's private state (`/var/lib/iot-fleet/build/`), which only `iot-fleet` can read.
- **`deploy`** sends the release to every device in the ring.

Then check an enrolled canary device:

```bash
iotctl status edge-rpi-1a2b3c4d                 # deployments and installed components
iotctl health edge-rpi-1a2b3c4d                 # core device status and recent logs
iotctl release verify-canary base p1 edge-rpi-1a2b3c4d
```

## Releasing a new version

1. **Change the component.** Bump `ComponentVersion` and the artifact `URI`s together. Published versions are immutable; `publish` never overwrites a registered version's artifacts. If a registered version's artifacts here differ from what was uploaded (an edited file with no version bump, or `mgt-station/install.sh` not re-run after editing `edge/host-prep.sh`), `publish` refuses and tells you to bump the version. Changes to the device baseline itself go through `edge/host-prep.sh` and a new HostUpdate version.
2. **Prepare and publish:** `iotctl release prepare base p2`, then `iotctl release publish-release base p2`.
3. **Canary:** `iotctl release deploy Base-Canary p2` ◀ APPROVAL POINT.
4. **Promotion checks:** run `iotctl release verify-canary base p2 <canary-thing>` on one canary device **of each architecture** you run (Raspberry Pi `aarch64`, Intel NUC `x86_64`). All of these must hold:
   - the thing is in `Base-Canary` (and not in `Base-Prod`);
   - the deployment `SUCCEEDED`;
   - every component matches the manifest, and none is broken;
   - the core device is `HEALTHY`;
   - a `check` job on the device shows the host update applied (release, `result=ok`), the device's package state equal to the change set's, no baseline drift and no pending reboot. If `iotctl device check` reports `reboot_required=yes`, reboot the canary with `iotctl device reboot <thing>` first.
5. **Production:** `iotctl release deploy Base-Prod p2` ◀ APPROVAL POINT.
   - It is refused without a canary pass for this exact manifest.
   - It is also refused if the production ring holds devices of an architecture that no canary pass covered. A change that works on a Pi can still fail on a NUC.

Manifests are SHA-256-locked. Malformed or missing values stop before any AWS call. Deployments, canary verifications and the deployment history record the person who ran them.

Other release commands: `iotctl release status <ring>`, `iotctl release history <ring>`, `iotctl release cancel <ring>`.

### Rollout, failure and rollback behavior

These settings live in `deployment.template.json`:

- **Rollout rate:** 2 devices per minute, doubling after every 2 successes, up to 20 per minute.
- **Abort:** the deployment is canceled when **20%** of executions fail, once at least **2** have run. With one or two canary devices it may never trip, so `verify-canary` is the gate.
- **Per-device rollback:** `failureHandlingPolicy: ROLLBACK` returns a failing device to its previous Greengrass component state.
- **Cancel:** `iotctl release cancel <ring>` stops a rollout. Devices that already succeeded keep that release. To roll them back, redeploy the previous manifest: `iotctl release history Base-Prod`, then `iotctl release deploy Base-Prod p1 --rollback`.
- **What Greengrass rollback does not cover:** OS packages, firmware and the host baseline. A Greengrass rollback of a Base release does not undo them.

## Extending the registry

The registry is generic: another folder under `mgt-station/services/<name>/` with a `service.conf`, a `deployment.template.json` and its own `components` folder adds a pair of rings (`<Name>-Canary`, `<Name>-Prod`) that `tests/test_services.sh` exercises with a fixture. The lab ships none. Once one is registered, every device runs exactly one service: `iotctl enroll approve --service <Name>-Canary` chooses it, and `iotctl rings add` changes it, with confirmation. Rules the registry enforces: non-overlapping component prefixes, no component claimed twice, a template that matches the release, and no root components outside Base.

`workstation/components/build-artifact.sh` builds self-contained per-architecture component artifacts from pinned Ubuntu packages, for components that need programs beyond the host baseline.

## Troubleshooting

| Symptom | Check |
|---|---|
| `deploy Base-Prod` is refused: `no canary verification` | No canary pass for this exact manifest. Run `iotctl release verify-canary base <release> <canary-thing>` |
| `deploy Base-Prod` is refused: `has devices with no canary verification of …` | The production ring holds a device type that no canary covered. Verify a canary device of that architecture (add one to `Base-Canary` if you have none) |
| `verify-canary base` fails on the host report | `iotctl device check <thing>`: reboot if `reboot_required=yes`; see `host_update_detail` for a failed update, and compare `packages_sha256` with `host_update_packages_to` |
| `publish-release base` says `changes-<arch>.zip` or `nucleus-<arch>.zip` is missing | On the workstation: `workstation/hostupdate.sh build …` and `workstation/image.sh hostupdate-artifact` (after `pin-greengrass`), commit, and update the station |
| HostUpdate fails: `package state … is not one this change set was built from` | The device's packages changed outside HostUpdate, or it runs an image whose state was never recorded. See [Host update recovery](DEVICE-MANAGEMENT.md#host-update-recovery) |
| `prepare` says the manifest already exists | Manifests are immutable. Choose a new release name (`p3`, `p4`…) |
| `invalid ring` or `unknown service` | Ring names are `Base-Canary` / `Base-Prod`: `iotctl release services` lists them |
| A component change doesn't reach the devices; `publish` logged `already registered (DEPLOYABLE); artifacts left untouched` | That version was already published, so nothing was uploaded. Bump `ComponentVersion` and the artifact `URI`s together, then prepare and publish a new release |
