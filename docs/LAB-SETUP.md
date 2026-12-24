# Lab setup: resetting for a fresh install

Use this document to reset the simple lab: either the devices only, to run the lifecycle tests again on the same setup, or everything, to start again from [FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md) with a new workstation, a new management station, a clean AWS account and reflashed devices.

**Everything here is destructive.** It deletes device identities, releases and logs. Nothing can be recovered afterwards, and every device has to be reflashed and enrolled again.

## Which situation you're in

**A. A new test run on the same setup.** Keep AWS, the management station and the workstation; put the devices back to a just-flashed state. See [Reset between test runs](#reset-between-test-runs). Quick, and it re-tests enrollment and the first deployment.

**B. Replacing only the workstation.** Nothing needs resetting: follow [ADD-WORKSTATION.md](ADD-WORKSTATION.md).

**C. A complete rebuild.** Remove every fleet resource from the AWS account, replace the management station, clear the workstation and reflash the devices. See [Complete lab rebuild](#complete-lab-rebuild-in-order). The AWS account and your IAM user (Step 2.1) stay.

## Reset between test runs

Situation A. On the management station:

1. **Stop rollouts.** Cancel any job still in progress with `iotctl device cancel <job-id>` ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md)). Leave the ring deployments in place: a re-enrolled device joining a ring receives that ring's current deployment.
2. **Retire each device:** `iotctl retire <thing>` to preview, then `iotctl retire <thing> --apply --confirm <thing> --skip-drain`. This revokes and detaches the device's certificate, removes it from its rings, deletes its core device record and its thing, closes its tunnels and unpins its SSH host key. Retiring through `iotctl` is itself part of the lifecycle under test, so prefer it.
3. **Clear refused or stale enrollment requests:** `iotctl enroll queue`, and reject anything left from the old run.
4. **Optional: clean what retirement leaves in AWS.** Revoked certificates stay for audit, and the devices' log groups stay. To remove them, and anything a failed retirement left behind, run the teardown in devices-only mode from the workstation (signed in, Step 2.4):

   ```bash
   workstation/teardown-aws.sh --devices-only                                  # inventory: lists, changes nothing
   workstation/teardown-aws.sh --devices-only --apply --confirm <account id>   # delete
   ```

   It removes `edge-*` things, their certificates and the detached REVOKED ones, `edge-*` core devices, tunnels, `iotfleet-*` jobs and the `/aws/greengrass/*` log groups. It keeps the releases, components, rings, policies, roles, bucket and the station's access.
5. **Optional: return the rings to a known release.** To start from the first releases again, deploy them to each ring (`iotctl release deploy …`). A canary pass recorded for a release stays recorded; re-run `verify-canary` after the devices are back.
6. **Reflash and re-enroll.** Reflash each device with the current image ([Edge devices](#edge-devices)), write a new token, boot it and approve it again. Thing names don't change: a NUC's name comes from its hardware, and a Pi's from its serial number.

The image doesn't need rebuilding unless the management station changed (a new station means new CAs and a new SSH key, so a [complete rebuild](#complete-lab-rebuild-in-order)). The HostUpdate package states stay valid as long as you flash the same image builds.

## Complete lab rebuild, in order

1. **Keep what you need.** Note the values you'll reuse: the region, the station's address and edge networks, and `DEVICE_EXTRA_BUCKETS` from the old `/etc/iot-fleet/station.env` (the AWS-owned Greengrass bucket names you found in the lab still apply).
2. **Stop everything that talks to AWS.** Power off every device and the old management station, so nothing re-creates what you delete.
3. **Remove the fleet's AWS resources** from the workstation, signed in with `aws login` (Step 2.4): [Remove the fleet's AWS resources](#remove-the-fleets-aws-resources).
4. **Management station:** delete the old VM and its disk ([Management station](#management-station)).
5. **Workstation:** clear its local state, or start a new VM ([Administrator workstation](#administrator-workstation)).
6. **Repository:** retire the old images' package states, and rebuild the change sets after the new images exist ([Lab state in the repository](#lab-state-in-the-repository)).
7. **Rebuild** from [FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md) Step 2.3, then the new images and devices ([Edge devices](#edge-devices), [Then](#then)).

## Remove the fleet's AWS resources

`workstation/teardown-aws.sh` does it, in the order AWS needs (later parts fail while earlier ones still refer to them). Run it first without options: it only reads, and prints every deletion it would make as `would: aws …`. Check that everything listed belongs to the lab.

```bash
workstation/teardown-aws.sh                                     # inventory: changes nothing
workstation/teardown-aws.sh --apply --confirm <account id>      # delete
workstation/teardown-aws.sh                                     # again: it should list nothing
```

`--confirm` must repeat the account ID in `workstation/env.sh`, and the script stops if the profile is signed in to a different account. What it removes, in order:

| Part | Removes |
|---|---|
| 1. Greengrass | deployments to the rings (active ones cancelled first), `edge-*` core devices, every version of the `com.ne2z.*` components |
| 2. Tunnels and jobs | open tunnels to `edge-*` things, `iotfleet-*` jobs, and the rings' Greengrass deployment jobs |
| 3. Things and certificates | `edge-*` things (their certificates detached), then the fleet's certificates: attached to an `edge-*` thing, carrying the device policy, or REVOKED and attached to nothing. Each is detached from its policies, set INACTIVE unless already REVOKED, and deleted |
| 4. IoT setup | the device IoT policy and its versions, the role alias, the rings (`*-Canary`, `*-Prod`) |
| 5. Roles Anywhere | the profile and trust anchor `iot-fleet-station` |
| 6. IAM | `IoTFleetStationRole` and its instance profile, and `GreengrassV2TokenExchangeRole`, each with its policies |
| 7. S3 | the artifact bucket, every object version and delete marker included |
| 8. Logs | the `/aws/greengrass/*` log groups |

Detaching is asynchronous: if a thing or certificate refuses to go, wait a minute and run the script again. If the old management station ran on EC2, terminate that instance (or detach its instance profile) first.

The script acts on names, not on a record of what it created. That is why the lab wants an account of its own: anything else in it called `edge-*`, `com.ne2z.*`, `*-Canary`, `*-Prod` or `/aws/greengrass/*` goes too. `GreengrassV2TokenExchangeRole` is AWS's suggested default name, so check that nothing else in the account uses it.

## Closing the account instead

Closing the AWS account and creating a new one also gives a clean slate, but a closed account's root email address can't be reused for a new account, and the account stays visible for its 90-day post-closure period. Cleaning in place with the teardown script is quicker for routine resets. Details: [Close an AWS account](https://docs.aws.amazon.com/accounts/latest/reference/manage-acct-closing.html).

## Administrator workstation

**New VM:** nothing to clean. Follow [Part 1](FIRST-TIME-SETUP.md#part-1-the-administrator-workstation).

**Reusing a VM:**

```bash
# AWS profile and cached sign-in
aws logout --profile fleet                      # deletes the cached aws login credentials
aws configure list-profiles                     # remove the fleet section from ~/.aws/config
# local state in the clone: env.sh, ca.pem, build/, ssh/, releases history, enrollments ...
git -C ~/source/iot-fleet clean -ndX           # preview: lists only files .gitignore covers
git -C ~/source/iot-fleet clean -fdX           # delete them
# old host key: the new management station gets a new one
ssh-keygen -R <management-station>
```

`git clean -X` removes only ignored files. Committed files, including the pins `workstation/image/base-images.lock` and `workstation/image/greengrass/artifacts.lock`, stay. Delete old image files (`edge-*.img.xz`, `edge-image-bundle-*.tar`) too: they contain the old management station's CA certificate and SSH key.

## Lab state in the repository

Most of the lab's state lives in ignored files (`env.sh`, `build/`, `enrollments/`, …), and the workstation section removes them. HostUpdate keeps some lab state in **committed** files, because Base releases publish them:

| Committed file | After a rebuild |
|---|---|
| `mgt-station/services/base/components/com.ne2z.platform.HostUpdate/states/<arch>/<sha>.status.xz` | the package states of the old images and old change sets. New images have new states, and no device will report the old ones again: retire them all (below) |
| `…/com.ne2z.platform.HostUpdate/changes-aarch64.zip`, `changes-x86_64.zip` | built from the old states; rebuild them after the new images' states are recorded |
| `…/com.ne2z.platform.HostUpdate/nucleus-aarch64.zip`, `nucleus-x86_64.zip`, `workstation/image/greengrass/artifacts.lock`, `workstation/image/base-images.lock` | version pins, not lab state. Keep them, or re-pin if you want newer versions |
| `recipe.yaml` component versions | keep them. The new account has no components, so the versions can stay where they are |

Retire the old states:

```bash
workstation/hostupdate.sh states list        # one line per state: <arm64|amd64> <sha256>
workstation/hostupdate.sh states list | while read -r arch sha; do
  workstation/hostupdate.sh states retire "$arch" "$sha"
done
```

After the new images are built: record their states (`workstation/hostupdate.sh states add arm64 build/image/<rpi image>.dpkg-status`, then `amd64` with the NUC image), then run `workstation/hostupdate.sh build --snapshot <the images' snapshot>` and commit. `iotctl release publish-release base` refuses until the change sets exist.

## Management station

**New VM:** follow [Part 3](FIRST-TIME-SETUP.md#part-3-the-management-station). The installer creates new CAs, a new SSH key and new enrollment state.

**The old VM:** delete it and its disk. `/etc/iot-fleet/private` holds the old station CA and Roles Anywhere CA keys, and `/var/lib/iot-fleet` holds the SSH key that old device images accept. With the AWS side removed they open nothing in AWS, but there's no reason to keep them.

## Edge devices

Every device must be reflashed with an image built from the **new** management station's bundle ([DEVICE-SETUP.md](DEVICE-SETUP.md)). Old images trust the old station CA and SSH key, and they'd fail to enroll with the new station. Old enrollment tokens are worthless: the new station has none of their hashes. After reflashing, write a new token for each device (Pi card, NUC EFI partition or `IOT-TOKEN` stick) and enroll it again.

## Then

Start at [FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md), Step 2.3: the account and your IAM user stay. If you kept the workstation's `env.sh`, Step 2.4 (sign in) is the first one to run. When you install the new management station, put the saved `DEVICE_EXTRA_BUCKETS` back in its `station.env`.

Before the first Base release:
1. Build both images from the new station's bundle ([DEVICE-SETUP.md](DEVICE-SETUP.md)).
2. Record their package states and build the change sets ([Lab state in the repository](#lab-state-in-the-repository)).
3. Commit, and update the management station.

Afterwards, the [sandbox acceptance sequence](TESTING.md#sandbox-acceptance-sequence-one-pi-and-one-nuc) is a good first exercise of the new installation.
