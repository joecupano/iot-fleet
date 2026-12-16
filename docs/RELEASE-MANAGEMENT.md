# Release management

This document covers the platform software on the edge devices and how it reaches the fleet through AWS IoT Greengrass: the Base components, how a release is prepared and verified, and how it is staged through the rings.

This branch ships no application. The registry holds only Base, and every device runs only Base. Base carries only AWS-provided components, so there is nothing to build or publish: a release is a manifest that pins component versions.

Every command runs as `iotctl …` from your own account on the management station, and each one is audited.

## Key ideas

- **Greengrass nucleus lite:** the small agent on each device that receives software from AWS and runs it. It is part of the device requirements ([ONBOARDING.md](ONBOARDING.md#device-requirements)), not deployed.
- **Base:** the one entry in the registry (`mgt-station/services/base/`). It carries the platform components to every device and has two files:
  - `service.conf`: its name and components;
  - `deployment.template.json`: what a deployment looks like.
- **Component:** one piece of software Greengrass manages, with a name and a version. A published component version never changes; a change means a new version.
- **Deployment:** an instruction from AWS to every device in a thing group: "run exactly these component versions, with these settings". A device that joins the group receives the group's current deployment automatically.
- **Ring:** a thing group used for staged deployments. `Base-Canary` holds a few devices that get every release first; `Base-Prod` is production.
- **Ring membership rules:**
  - Every device is in exactly one Base ring.
  - A ring can mix device types (Raspberry Pi and Intel NUC).
  - Enrollment sets the ring (`iotctl enroll approve <thing> --base …`); `iotctl rings add` moves a device between canary and production later ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#change-a-devices-rings)).
- **Release manifest:** the record of one release (`releases/base/<name>.env`) holding the exact version of every component. The same manifest is deployed to the canary ring, checked, then deployed unchanged to production.

## What Base runs

`iotctl release services` lists the registry, its rings and components.

| Component | Source | Does |
|---|---|---|
| `aws.greengrass.SecureTunneling` | AWS | lets the management station open secure tunnels to the device. It is the path for interactive shells, so **every device must stay in a Base ring** |
| `aws.greengrass.SystemLogForwarder` | AWS | sends Greengrass logs to CloudWatch |

Only Base may deploy AWS-provided `aws.greengrass.*` components. The registry refuses anything else.

Greengrass nucleus lite itself is not a deployable component: it cannot replace itself during a deployment. The device baseline, packages and nucleus lite are managed outside this repository's scope.

---

## Your first release

Do this once, after [first-time setup](FIRST-TIME-SETUP.md). It can come before or after you enroll your first device ([ONBOARDING.md](ONBOARDING.md)); a device enrolled before any deployment exists simply waits for its ring's deployment.

On the station:

```bash
iotctl release prepare base p1                 # pins the AWS components
iotctl release render Base-Canary p1           # prints the deployment JSON (no AWS)
iotctl release deploy Base-Canary p1           # ◀ APPROVAL POINT
```

- **`prepare base <release>`** writes the release manifest `releases/base/<release>.env`.
  - AWS components default to the latest version in your region, looked up once.
  - Use `--component NAME=VERSION` to pin a different version.
  - Base has no settings.
- **`render`** prints exactly what will be deployed, without calling AWS. A copy is kept in the station's private state (`/var/lib/iot-fleet/build/`), which only `iot-fleet` can read.
- **`deploy`** sends the release to every device in the ring.

Then check an enrolled canary device:

```bash
iotctl status edge-rpi-1a2b3c4d                 # deployments and installed components
iotctl health edge-rpi-1a2b3c4d                 # core device status and recent logs
iotctl release verify-canary base p1 edge-rpi-1a2b3c4d
```

## Releasing a new version

1. **Prepare:** `iotctl release prepare base p2`, pinning newer AWS component versions with `--component NAME=VERSION` or taking the latest.
2. **Canary:** `iotctl release deploy Base-Canary p2` ◀ APPROVAL POINT.
3. **Promotion checks:** run `iotctl release verify-canary base p2 <canary-thing>` on one canary device **of each architecture** you run (Raspberry Pi `aarch64`, Intel NUC `x86_64`). All of these must hold:
   - the thing is in `Base-Canary` (and not in `Base-Prod`);
   - the deployment `SUCCEEDED`;
   - every component matches the manifest, and none is broken;
   - the core device is `HEALTHY`.
4. **Production:** `iotctl release deploy Base-Prod p2` ◀ APPROVAL POINT.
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
- **What Greengrass rollback does not cover:** OS packages, firmware and the host baseline.

## Extending the registry

The registry is generic: another folder under `mgt-station/services/<name>/` with a `service.conf`, a `deployment.template.json` and, for custom components, its own `components` folder adds a pair of rings (`<Name>-Canary`, `<Name>-Prod`) that `tests/test_services.sh` exercises with a fixture. This branch does not ship one, and devices are enrolled only into Base rings (`iotctl enroll approve --base`, `iotctl rings`), so wiring in application software also means extending enrollment and ring membership. Rules the registry enforces: non-overlapping component prefixes, no component claimed twice, a template that matches the release, and no root components outside Base.

## Troubleshooting

| Symptom | Check |
|---|---|
| `deploy Base-Prod` is refused: `no canary verification` | No canary pass for this exact manifest. Run `iotctl release verify-canary base <release> <canary-thing>` |
| `deploy Base-Prod` is refused: `has devices with no canary verification of …` | The production ring holds a device type that no canary covered. Verify a canary device of that architecture (add one to `Base-Canary` if you have none) |
| `prepare` says the manifest already exists | Manifests are immutable. Choose a new release name (`p3`, `p4`…) |
| `invalid ring` or `unknown service` | Ring names are `Base-Canary` / `Base-Prod`: `iotctl release services` lists them |
