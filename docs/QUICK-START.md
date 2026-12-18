# Quick start

The steps alone, for readers who already know AWS Organizations, IAM Identity Center and Linux server administration. For explanations, the security model and the details of every script, see [FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md) (Parts 1 to 5), [SECURITY-MODEL.md](SECURITY-MODEL.md) and [DEVICE-SETUP.md](DEVICE-SETUP.md) (Part 6).

**Steps are numbered Step P.N** (Part, then step), the same numbers as in FIRST-TIME-SETUP.md, so the two documents can be used side by side. Each step names the machine it runs on. The AWS scripts are named `1_…sh` to `9_…sh`; their file numbers are not step numbers, and Part 3 shows both.

| Part | Where | Steps |
|---|---|---|
| 1. Workstation | workstation | 1.1 to 1.3 |
| 2. AWS console setup (by hand), the account administrator | AWS console; workstation for Step 2.7 | 2.1 to 2.15 |
| 3. AWS IoT setup (scripts), the IoT administrator | workstation | 3.1 to 3.6 |
| 4. Management station | management station, workstation | 4.1 to 4.6 |
| 5. Track administrator access | AWS console | 5.1 to 5.2 |
| 6. Device images | workstation | 6.1 to 6.4 |

**Two paths.** The steps depend on where the management station runs:

- **IAM Roles Anywhere (default):** `CRED_MODE=rolesanywhere`. The station's role needs its CA certificate, so the account administrator creates it after the first install, as Step 4.5.
- **EC2 (option):** `CRED_MODE=ec2`. The account administrator creates the role and instance profile before you build the station (Step 2.15).

## Before you start

- **Workstation:** Ubuntu 24.04 (WSL2 works), a browser, and SSH access to the management station.
- **Management station:** a fresh, dedicated Ubuntu Server 24.04 host with outbound HTTPS to AWS. Edge devices must reach it on TCP 443, 8443, 8883 and 8884 and UDP 53 and 123. Allow these only from the device networks.
- **An AWS account that will become the Organization's management account**, with its root user.

## Part 1: Administrator workstation

### Step 1.1: Install the base tools (workstation)

```bash
sudo apt install -y git curl unzip openssl python3 openssh-client
```

### Step 1.2: Clone the repository and run the tests (workstation)

```bash
git clone https://github.com/joecupano/iot-fleet && cd iot-fleet
tests/run.sh                                   # offline checks; must pass
```

Run every later workstation command from this `iot-fleet` directory.

### Step 1.3: Install the image-building tools (workstation; needed for Part 6)

For building edge images and writing Pi cards, NUC disks and token sticks. All image work happens on the workstation; the management station takes no part:

```bash
sudo apt install -y xz-utils qemu-utils qemu-user-static binfmt-support cloud-guest-utils e2fsprogs \
  gpg ubuntu-keyring ubuntu-cloudimage-keyring  # workstation/image/build-image.sh (qemu-user-static: arm64 images on x86_64)
sudo snap install rpi-imager                   # writes each Pi's card; on WSL2, use Raspberry Pi Imager on Windows
sudo apt install -y binutils                   # workstation/components/build-artifact.sh (component artifacts)
```

You also need an SD-card reader for Pis, and for NUCs a USB SSD enclosure or an Ubuntu live USB, plus a USB stick for tokens.

## Part 2: AWS console setup (by hand)

**Part 2 is the AWS account administrator's duty and is done in the console, before any script that signs in.** The account administrator maintains the Organization, accounts, identities, groups, IAM and policies. The only script in Part 2 is Step 2.7, which needs no credentials and only renders the policy text to paste. The IoT administrator (Part 3) maintains the devices and fixture services through AWS IoT and Greengrass, with no IAM or Organization access. One person can hold both duties in a small lab, through different groups.

Click-by-click instructions for each step: [FIRST-TIME-SETUP.md, Part 2](FIRST-TIME-SETUP.md#part-2-aws-console-setup-by-hand).

| Step | Do this | Done when |
|---|---|---|
| [2.1](FIRST-TIME-SETUP.md#step-21-secure-the-management-accounts-root-user) | Root user: MFA on, no access keys | root has MFA and no keys |
| [2.2](FIRST-TIME-SETUP.md#step-22-create-the-organization-unit-and-the-fleet-account) | An AWS Organization (all features) with one new member account, the **fleet account** (for example `iot-fleet`). Root MFA on each account | both accounts are listed |
| [2.3](FIRST-TIME-SETUP.md#step-23-enable-iam-identity-center) | IAM Identity Center enabled as an **organization instance** | the dashboard shows it; note its region |
| [2.4](FIRST-TIME-SETUP.md#step-24-require-mfa-at-every-sign-in) | MFA required at every sign-in | the setting shows "every time" |
| [2.5](FIRST-TIME-SETUP.md#step-25-create-the-groups) | Groups (exact names): `IoTFleetAdmins`, `IoTFleetOrgAdmins`, `IoTFleetIoTAdmins`, `IoTFleetOperators`, `IoTFleetBreakGlass` | all five exist |
| [2.6](FIRST-TIME-SETUP.md#step-26-create-users) | Users, added to their groups (account administrator in `IoTFleetAdmins` and `IoTFleetOrgAdmins`; IoT administrator in `IoTFleetIoTAdmins`) | each accepted the invitation and registered MFA |
| [2.7](FIRST-TIME-SETUP.md#step-27-render-the-policies) | On the workstation, no credentials: `workstation/2_create_folder-n-environment.sh --account <fleet account id>`, then `workstation/lib/policy.sh render --org-id <id> --management-account <id> --idc-region <region>` | `workstation/build/policies/` holds the files; hand them to the account administrator |
| [2.8](FIRST-TIME-SETUP.md#step-28-create-the-two-administrator-permission-sets) | Permission sets `AdministratorAccess` (4-hour sessions) and `IoTFleetOrgAdministrator` (the AdministratorAccess policy, 1-hour sessions) | both exist |
| [2.9](FIRST-TIME-SETUP.md#step-29-create-the-three-people-permission-sets) | Permission sets `IoTFleetIoTAdministrator`, `IoTFleetReadOnly`, `IoTFleetBreakGlass`, each with its rendered inline policy | all three exist |
| [2.10](FIRST-TIME-SETUP.md#step-210-assign-them-to-groups-not-to-users) | Each group assigned its permission set on the **fleet account**; `IoTFleetOrgAdministrator` to `IoTFleetOrgAdmins` on the **management account** only | the assignments are listed |
| [2.11](FIRST-TIME-SETUP.md#step-211-check-the-sign-in) | Open the AWS access portal URL and sign in | the portal lists each account with the right sets. Keep the access portal URL and the Identity Center region at hand |
| [2.12](FIRST-TIME-SETUP.md#step-212-create-the-device-role-and-the-artifact-bucket) | Fleet account: the role `GreengrassV2TokenExchangeRole` (trust policy and inline policy) and the artifact bucket with its policy | both exist |
| [2.13](FIRST-TIME-SETUP.md#step-213-attach-the-service-control-policy) | Management account: the service control policy `IoTFleetGuardrails`, attached to the fleet account | the fleet account is its only target |
| [2.14](FIRST-TIME-SETUP.md#step-214-set-up-the-audit-trail-and-the-alerts) | The organization trail, and the alert topics and rules in the management and fleet accounts | every subscription email confirmed |
| [2.15](FIRST-TIME-SETUP.md#step-215-create-the-stations-role-ec2-station-only) | **EC2 station only:** the station's role and instance profile | the role exists; Roles Anywhere stations skip this |

## Part 3: AWS IoT setup (workstation, the IoT administrator)

Run these on the **workstation**, from the `iot-fleet` directory you cloned in Step 1.2, signed in as the IoT administrator. Never run them on the management station; the scripts refuse to. They hold no IAM, Organization or Identity Center rights, and a test checks that none of them makes such a change.

```bash
workstation/1_install_aws-cli.sh                         # Step 3.1  AWS CLI v2
workstation/3_configure_credentials.sh                   # Step 3.2  profile "fleet": fleet account, IoTFleetIoTAdministrator
                                                         #           (add --use-device-code if there's no local browser)
workstation/4_verify_console-setup.sh                    # Step 3.3  read-only: does the console setup match the repository?
workstation/5_create_role-alias.sh                       # Step 3.4  the role alias for the device role
workstation/6_create_iot-core-device-policy.sh           # Step 3.5  IoTFleetCoreDevicePolicy
workstation/7_create_iot-deployment-groups.sh            # Step 3.6  Base-Canary/Prod
```

If Step 3.3 reports `FAIL`, send the output to the account administrator, who fixes the console and pastes the named file again. The service control policy `IoTFleetGuardrails` lets only `IoTFleetStationRole` deploy, issue device certificates or open tunnels in the fleet account, so lifecycle work goes through `iotctl` on the management station, not the AWS CLI.

When the SSO session expires (`Token has expired`), run `aws sso login --profile fleet`, adding `--use-device-code` if there's no local browser. Steps 3.3 to 3.6 are safe to re-run.

## Part 4: Management station

### Step 4.1: Set up SSH access (workstation)

```bash
ssh-keygen -t ed25519                          # if you don't already have a key
ssh-copy-id <you>@<management-station>
ssh <you>@<management-station>
```

### Step 4.2: Get the code (management station)

```bash
git clone https://github.com/joecupano/iot-fleet iot-fleet && cd iot-fleet
```

Don't install compilers or `-dev` packages on the management station, and don't run anything in `workstation/` there. `install.sh` installs AWS CLI v2, and `localproxy` and `aws_signing_helper` from `mgt-station/bin/`.

### Step 4.3: Create `station.env` (management station)

```bash
cp mgt-station/station.env.example station.env
```

Edit it and replace every placeholder:

| Setting | Value |
|---|---|
| `AWS_REGION`, `ACCOUNT_ID`, `ART_BUCKET`, `TES_ROLE`, `TES_ALIAS`, `DEVICE_POLICY` | copy these values from `workstation/env.sh` on the workstation (not the whole file) |
| `STATION_HOST` | the management station's own name (or IP); devices do not use it |
| `STATION_EDGE_IP` | the management station's own IP address on the edge device network; devices reach the station only by this IP |
| `EDGE_NETWORKS` | the edge device networks as comma-separated CIDRs; never `0.0.0.0/0` |
| `STATION_ENROLL_PORT` | `8884` |
| `CRED_MODE` | `rolesanywhere` (default) or `ec2` |
| `RA_*` | leave these out for now |
| `SUDO_NOPASSWD` | `0` (the default) or `1` |

### Step 4.4: Install (management station)

```bash
sudo mgt-station/install.sh --env station.env
```

- **Roles Anywhere (default):** the run ends with a warning that AWS access isn't configured yet. That is expected. Go to Step 4.5.
- **EC2 option:** the install is complete. Go to Step 4.6.

### Step 4.5: Roles Anywhere handoff (default; skip on EC2)

The station's role needs the CA that Step 4.4 created, so it is created now, in the console by the account administrator ([FIRST-TIME-SETUP.md, Step 4.5](FIRST-TIME-SETUP.md#step-45-roles-anywhere-handoff-on-premises-vm-only)). On the **workstation**, fetch the public CA certificate and give it to the account administrator:

```bash
scp <you>@<management-station>:/etc/iot-fleet/rolesanywhere-ca.pem ca.pem
```

The account administrator creates the trust anchor `iot-fleet-station`, the role `IoTFleetStationRole` and the profile `iot-fleet-station`, and returns the three ARNs. Then run `workstation/4_verify_console-setup.sh --station`.

On the **management station**, add the three `RA_*` lines to `station.env` and run the installer again:

```bash
sudo mgt-station/install.sh --env station.env      # should finish without the warning
```

### Step 4.6: Add administrators and check AWS access (management station)

```bash
sudo usermod -aG iot-management <admin>        # once for each administrator
# that administrator logs out and back in, then runs:
iotctl endpoints                               # first AWS call; confirms the station's credentials work
```

## Part 5: Track administrator access

Once `iotctl endpoints` works ([FIRST-TIME-SETUP.md, Part 5](FIRST-TIME-SETUP.md#part-5-track-administrator-access)):

1. **Step 5.1, test the alert:** sign in to the access portal, open `AdministratorAccess` on the fleet account, and check that an `iot-fleet-access-elevated-session` alert email arrives.
2. **Step 5.2, review:** check the members of `IoTFleetAdmins`, `IoTFleetOrgAdmins` and `IoTFleetIoTAdmins`, and optionally shorten the `AdministratorAccess` session.

Administrator access to the fleet account is a standing assignment, tracked by alerts, with no approval step. Organization-level changes (the SCP, permission sets, the trail) are the account administrator's, with `IoTFleetOrgAdministrator`. Every session alerts.

## Part 6: Build the device images (workstation)

Everything here runs on the workstation. The management station builds nothing: `install.sh` already published its public identity (CA certificate, SSH public key, `station.conf`) in `/etc/iot-fleet/public/`, and the bundle step copies it with `scp`. Use a clone at the same commit the station runs. Full details: [DEVICE-SETUP.md, Build the image](DEVICE-SETUP.md#build-the-image).

### Step 6.1: Pin the base images and Greengrass (once per version)

The repository already pins the releases below (checked 2026-12-10). You can skip to Step 6.2 unless you want newer ones.

```bash
# Raspberry Pi: Ubuntu 24.04.5 preinstalled server image (Pi 4 and Pi 5)
workstation/image.sh pin-base rpi https://cdimage.ubuntu.com/releases/24.04/release/ubuntu-24.04.5-preinstalled-server-arm64+raspi.img.xz b23371a5c8d02f612c26e7c18cacb81c5a48f968c7c66a2645391320aa94351e
# NUC: Ubuntu 24.04 server cloud image, release 20261017
workstation/image.sh pin-base nuc https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-amd64.img 04e8f2461a16a44e78a370284471f29616cdd9baf1893df25807b71f985b6c94
# Greengrass nucleus lite 2.7.0, one release .zip per architecture (arm64: Pi, amd64: NUC)
workstation/image.sh pin-greengrass --arch arm64 2.7.0 https://github.com/aws-greengrass/aws-greengrass-lite/releases/download/v2.7.0/aws-greengrass-lite-deb-arm64.zip bcf9906a697bf102e22aad6fa7ea21f4e2dc8918c70012a1bbc9e1e98c5d6e35
workstation/image.sh pin-greengrass --arch amd64 2.7.0 https://github.com/aws-greengrass/aws-greengrass-lite/releases/download/v2.7.0/aws-greengrass-lite-deb-x86-64.zip 5932bcdad632b1e1bf4dab95aae766ed15f82d9acb8dcbe842fc4101fff682e6
workstation/image.sh hostupdate-artifact               # the same nucleus lite pins, for host updates (HostUpdate component)
git add workstation/image/base-images.lock workstation/image/greengrass/artifacts.lock mgt-station/services/base/components/com.ne2z.platform.HostUpdate/nucleus-*.zip && git commit -m "Pin edge image inputs"
```

`pin-base` checks the release's signed `SHA256SUMS` against Ubuntu's keyring.

### Step 6.2: Create the bundles

```bash
workstation/image.sh bundle --platform rpi --station <you>@<management-station>   # writes edge-image-bundle-rpi.tar
workstation/image.sh bundle --platform nuc --station <you>@<management-station>   # writes edge-image-bundle-nuc.tar
```

They refuse to run if this clone's `edge/host-prep.sh` differs from the station's.

### Step 6.3: Build the images

```bash
sudo workstation/image/build-image.sh --platform rpi --bundle edge-image-bundle-rpi.tar
sudo workstation/image/build-image.sh --platform nuc --bundle edge-image-bundle-nuc.tar
```

The images are written to `build/image/edge-<platform>-<date>-<baseline>.img.xz`, each with a manifest and its package state (`.dpkg-status`).

### Step 6.4: HostUpdate artifacts (packages reach devices only this way)

```bash
workstation/hostupdate.sh states add arm64 build/image/edge-rpi-<date>-<baseline>.dpkg-status
workstation/hostupdate.sh states add amd64 build/image/edge-nuc-<date>-<baseline>.dpkg-status
workstation/image.sh hostupdate-artifact                         # nucleus lite, from the Greengrass pin
workstation/hostupdate.sh build --snapshot 20261208T000000Z       # first change set: updates since the images were built
git add mgt-station/services/base/components/com.ne2z.platform.HostUpdate && git commit -m "HostUpdate artifacts"
```

Then update the management station's clone and re-run `install.sh` ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#update-the-management-stations-code)).

## Done

The management station is ready and you have a Pi and a NUC image. Next:

1. Write the image to each device, then create and write its enrollment token, boot it and approve it: [DEVICE-SETUP.md, Prepare and enroll each device](DEVICE-SETUP.md#prepare-and-enroll-each-device).
2. Publish and deploy your first release: [RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md#your-first-release).

If a step fails, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).
