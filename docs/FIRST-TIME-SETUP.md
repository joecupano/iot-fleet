# First-time setup

This document takes you from nothing to a working management station, connected to AWS and ready to enroll edge devices (Raspberry Pi and Intel NUC). Do it once, in order.

## How to follow this guide

This is the **simple lab**: one AWS account, run by one person, for testing the lifecycle of the devices and their workloads (enrollment, rings, releases, host updates, device actions, certificate rotation, shell access, retirement). You are the administrator. You hold `AdministratorAccess` on the lab account, and scripts create every AWS resource. There is no AWS Organization, no IAM Identity Center, no service control policy and no alerting. [SECURITY-MODEL.md](SECURITY-MODEL.md#what-the-simple-lab-leaves-out) lists what that gives up compared with the multi-account design on the `main` branch.

Every action is a numbered **Step P.N**: Part *P*, step *N* within it. Everything else in this repository (the other documents, script messages and tests) refers to steps by the same numbers.

| Part | Where | What you do | Steps |
|---|---|---|---|
| [1. Workstation](#part-1-the-administrator-workstation) | your own machine | install tools, get this repository | 1.1 to 1.3 |
| [2. AWS setup](#part-2-aws-setup) | AWS console once, then workstation scripts | the lab account and your IAM user, then the device role, bucket, role alias, device policy and rings | 2.1 to 2.8 |
| [3. Management station](#part-3-the-management-station) | management station, and the workstation over SSH | build the server that runs the fleet, and give it AWS access | 3.1 to 3.6 |

When you finish, continue with [What next](#what-next).

**The AWS scripts run in file-name order.** `workstation/1_…sh` to `7_…sh` are Steps 2.2 to 2.8, one script per step. `workstation/4_create_aws-resources.sh` runs again in Step 3.5, for the station's access.

Replacing the workstation of an existing lab? Use [ADD-WORKSTATION.md](ADD-WORKSTATION.md) instead of this guide. Starting again from scratch? [LAB-SETUP.md](LAB-SETUP.md).

Related documents: [SECURITY-MODEL.md](SECURITY-MODEL.md) explains the keys, roles and trust, and [TROUBLESHOOTING.md](TROUBLESHOOTING.md) lists errors and fixes.

## The three machines

| Machine | What it is | Holds |
|---|---|---|
| **Administrator workstation** | your own Ubuntu laptop, desktop or VM | your short-lived `aws login` session, build tools, a clone of this repository |
| **Management station** | a dedicated Ubuntu 24.04 server or VM (on-premises or EC2) | the fleet's secrets and its AWS role. No build tools, no personal AWS credentials |
| **Edge devices (Raspberry Pi, Intel NUC)** | the edge devices in the lab | each device's own private key, created on the device |

Keep the workstation and the management station separate even in the lab: the lifecycle you test then matches the real design, where only the station holds the fleet's secrets and talks to the devices.

## Order at a glance

Each row finishes before the next starts.

| Step | Where | What |
|---|---|---|
| 1.1 | workstation | check requirements, install the base tools |
| 1.2 | workstation | clone this repository, run the offline tests |
| 1.3 | workstation | install the image-building tools (can wait until [DEVICE-SETUP.md](DEVICE-SETUP.md)) |
| 2.1 | AWS console | the lab account: root MFA, your IAM user with MFA and `AdministratorAccess` |
| 2.2 | workstation | `workstation/1_install_aws-cli.sh` |
| 2.3 | workstation, no credentials | `workstation/2_create_folder-n-environment.sh`: `env.sh` and the rendered policies |
| 2.4 | workstation, browser | `workstation/3_configure_credentials.sh`: the `fleet` profile, with `aws login` |
| 2.5 | workstation | `workstation/4_create_aws-resources.sh`: device role, artifact bucket |
| 2.6 to 2.8 | workstation | role alias, device IoT policy, deployment rings |
| 3.1 to 3.3 | management station host, workstation | Ubuntu Server 24.04, SSH, a clone, `station.env` |
| 3.4 | management station | `sudo mgt-station/install.sh --env station.env` |
| 3.5 | workstation, then management station | the station's AWS access: `workstation/4_create_aws-resources.sh --station …`; Roles Anywhere: add the `RA_*` lines and run the installer again |
| 3.6 | management station | add yourself to `iot-management`, `iotctl endpoints` |

---

## Part 1: The administrator workstation

The workstation is where you prepare things: you set up AWS, build device images and component artifacts, and build the management station over SSH. Its AWS sign-in is your own short-lived `aws login` session as the lab account's IAM user. Details are in [Reference: the workstation](#reference-the-workstation-and-what-passes-between-machines).

Steps in this part: **1.1** check requirements and install the base tools · **1.2** get the repository · **1.3** install the image-building tools.

### Step 1.1: Check requirements and install the base tools

- **Operating system:** Ubuntu 24.04 (desktop, server, a VM, or WSL2 on Windows). Other recent Debian-based systems usually work, but the commands here are tested on Ubuntu 24.04.
- **Size of a VM:** **4 GB RAM, 2 or more CPUs and a 60 GB disk** (40 GB at the very least). A workstation that only does the AWS setup runs in much less, but building device images needs about 25 GB free for one platform and 50 GB for both ([DEVICE-SETUP.md](DEVICE-SETUP.md#what-you-need)), and a failed build is expensive to find out about late. The Ubuntu Server installer's default layout (LVM) may allocate only about half the disk to `/`; after installing, check with `df -h /`, and extend it with `sudo lvextend -r -l +100%FREE /dev/ubuntu-vg/ubuntu-lv` if needed. An x86-64 host is best: it runs the Pi image's arm64 chroot through `qemu-user-static`, slowly but correctly.
- **Network:** internet access (AWS, GitHub, Ubuntu package mirrors) and SSH access to the management station. The workstation does not need to be on the device network.
- **A web browser** for the AWS sign-in (`aws login` opens a browser page to approve it; `--remote` lets you use a browser on another machine).

First, ensure operating system packages are current:

```bash
sudo apt update && sudo apt upgrade -y
```

Next, install the base tools, which the AWS scripts and `tests/run.sh` use. Most are already on Ubuntu:

```bash
sudo apt install -y git binutils curl unzip openssl python3 openssh-client
```

The AWS CLI is installed by a script in Step 2.2. Do not use the Ubuntu `awscli` package, which is version 1.

### Step 1.2: Get the repository

Clone the repository on the workstation. This clone is **the workstation's clone**; the management station gets its own in Step 3.2. Everything you run on the workstation is in `workstation/`; the management station never runs or installs those files.

```bash
git clone https://github.com/joecupano/iot-fleet iot-fleet && cd iot-fleet
tests/run.sh                     # all local checks; no AWS, network or device needed
```

From here on, run workstation commands from this `iot-fleet` directory.

Every script the documentation invokes is committed executable (Git mode `100755`). On a filesystem that drops executable bits, run scripts with `bash <script>`.

### Step 1.3: Install the image-building tools

| For | Install | Notes |
|---|---|---|
| Edge image build | `sudo apt install -y xz-utils qemu-utils qemu-user-static binfmt-support cloud-guest-utils e2fsprogs gpg ubuntu-keyring ubuntu-cloudimage-keyring` | `workstation/image/build-image.sh` loop-mounts images and chroots into them (needs `sudo`). `qemu-user-static` lets an `x86_64` workstation run the arm64 Pi image's chroot; `qemu-utils` converts the NUC cloud image; the keyrings verify Ubuntu's signed checksums |
| Component artifacts | `sudo apt install -y ubuntu-keyring` (apt, `dpkg-deb` and python3 are already there) | `workstation/components/build-artifact.sh` builds self-contained per-architecture component zips ([RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md#extending-the-registry)) |
| Writing devices | Pi: [Raspberry Pi Imager](https://www.raspberrypi.com/software/) (`sudo apt install rpi-imager`) and an SD-card reader. NUC: a USB SSD enclosure or an Ubuntu live USB, and a USB stick for tokens | See [DEVICE-SETUP.md](DEVICE-SETUP.md#3-write-the-image-workstation-or-the-nuc) |

**WSL2 note:** WSL2 works for the AWS setup. Image builds need loop devices and binfmt, which a default WSL2 kernel may not offer; a native Ubuntu workstation or VM is the safer choice. WSL2 cannot see SD-card readers by default, so run Raspberry Pi Imager on Windows instead.

---

## Part 2: AWS setup

One AWS account holds the whole lab, and you are its administrator. The only console work is Step 2.1: the account itself and the IAM user you sign in as. Everything else is a script on the workstation, run under that user's `aws login` session. Every script is safe to re-run, and each stops at the first error.

**Use an account for the lab only.** It's simplest with a fresh standalone account. [The lab teardown](LAB-SETUP.md) removes everything named like the fleet's resources (`edge-*` things, `com.ne2z.*` components, `*-Canary` and `*-Prod` thing groups, `/aws/greengrass/*` logs), so nothing else of those kinds should live in it.

**The fleet's region is `us-east-1`.** Every resource the scripts create is there. Another region works if you pass it to Step 2.3, but the documentation assumes `us-east-1`.

Steps in this part: **2.1** account and IAM user · **2.2** AWS CLI · **2.3** `env.sh` and the policies · **2.4** sign in · **2.5** device role and artifact bucket · **2.6** role alias · **2.7** device IoT policy · **2.8** rings.

### Step 2.1: Prepare the account and your IAM user

> **Where:** AWS console · **Account:** the lab account · **Needs:** nothing · **Done when:** you can sign in to the console as your IAM user with MFA, and you have noted the 12-digit account ID

1. **The account.** Create a new AWS account at <https://aws.amazon.com> (or pick a standalone account you keep for the lab). Sign in as the **root user**, open your account name (top right) → **Security credentials**, assign an **MFA device**, and delete any **access keys**. After this step the root user is for emergencies only.
2. **Your IAM user.** Open **IAM → Users → Create user**. Name it (for example `lab-admin`), tick **Provide user access to the AWS Management Console**, choose **I want to create an IAM user**, set a password, and choose **Next**. Under **Attach policies directly**, tick `AdministratorAccess`, then **Next** and **Create user**. Don't create access keys for it, now or later.
3. **Its MFA.** Sign out, sign in as the IAM user (use the sign-in URL the console showed, `https://<account id>.signin.aws.amazon.com/console`), open **Security credentials**, and assign an **MFA device**.
4. **Note the account ID**, shown at the top right of the console. Step 2.3 needs it.

`AdministratorAccess` includes what `aws login` needs. If you give the user narrower permissions instead, also attach the AWS managed policy `SignInLocalDevelopmentAccess`.

### Step 2.2: Install the AWS CLI

> **Where:** workstation · **Account:** none · **Needs:** Step 1.1 · **Done when:** `aws --version` prints 2.32.0 or later

- **Run:** `workstation/1_install_aws-cli.sh`
- **Does:** downloads the official AWS CLI v2 installer for your CPU (x86_64 or aarch64), installs or updates it under `/usr/local`, and prints `aws --version`. If `curl` or `unzip` is missing, it installs them with `apt-get` first. Re-run it to update an older CLI: `aws login` (Step 2.4) needs 2.32.0 or later.
- **Asks:** your `sudo` password. **Changes in AWS:** nothing.

### Step 2.3: Write `env.sh` and render the policies

> **Where:** workstation, no AWS credentials · **Needs:** Steps 1.2 and 2.1 (the account ID) · **Done when:** `workstation/env.sh` exists and `workstation/build/policies/` holds the rendered policies

```bash
workstation/2_create_folder-n-environment.sh --account <lab account id> --region us-east-1
```

It writes `workstation/env.sh` (the resource names every later script uses; it isn't committed) and renders every policy the scripts apply into `workstation/build/policies/`. It makes no AWS call. An existing `env.sh` is kept; `--force` writes it again.

| File | Applied to | Step |
|---|---|---|
| `tes-trust.json`, `tes.json` | the device role `GreengrassV2TokenExchangeRole`: trust and inline policy `IoTFleetTESScoped` | 2.5 |
| `art-bucket.json` | the artifact bucket's policy | 2.5 |
| `thing.json` | the device IoT policy `IoTFleetCoreDevicePolicy` | 2.7 |
| `station.json`, `station-trust-ec2.json`, `station-trust-rolesanywhere.json` | the station's role `IoTFleetStationRole`: inline policy `IoTFleetStation` and its trust | 3.5 |

You can read them before anything is applied: `workstation/lib/policy.sh render` renders them again, and `tests/run.sh` checks them.

### Step 2.4: Sign in from the workstation

> **Where:** workstation, with a browser · **Account:** lab · **Needs:** Steps 2.1 to 2.3 · **Done when:** the script prints `Signed in as arn:aws:iam::<account id>:user/<you>`

- **Run:** `workstation/3_configure_credentials.sh`
- **Does:** sets the `fleet` profile's region (and turns off the CLI pager), then runs `aws login --profile fleet`. A browser opens: sign in as your **IAM user** with its MFA and approve. The CLI receives short-lived credentials and refreshes them by itself for up to 12 hours. No access keys are created or stored. The script refuses a root-user sign-in.
- **Changes in AWS:** nothing. It writes `~/.aws/config` and a token cache in `~/.aws/login/cache` on the workstation.
- **No browser on this machine** (a VM, VDI, or over SSH): `workstation/3_configure_credentials.sh --remote`. The CLI prints a URL; open it in any browser, sign in, and paste the authorization code back.
- **Later:** when commands fail because the session has expired, run the script again, or `aws login --profile fleet`. `aws logout --profile fleet` ends the session early.

`workstation/env.sh` sets `AWS_PROFILE=fleet`, so the scripts use this profile. For commands you type by hand: `export AWS_PROFILE=fleet`.

### Step 2.5: Create the device role and the artifact bucket

> **Where:** workstation · **Account:** lab · **Needs:** Step 2.4 · **Done when:** the script ends with `next: workstation/5_create_role-alias.sh`

- **Run:** `workstation/4_create_aws-resources.sh`
- **Does:** checks that the profile is signed in to the account in `env.sh`, renders the policies, then:
  - **the device role** `GreengrassV2TokenExchangeRole`. Devices never hold AWS keys: each presents its certificate to the IoT credentials provider and receives short-lived credentials for this role. Its inline policy `IoTFleetTESScoped` is the complete list of what device software can do in AWS: read the fleet's component artifacts, and write its own Greengrass log streams.
  - **the artifact bucket** `iot-fleet-artifacts-<account id>`, where the station publishes component artifacts and devices only read. Public access is blocked, encryption is SSE-S3, versioning is on, and its policy refuses non-HTTPS requests and writes from the device role.
- **Re-running** brings both back in line with the rendered policies: it re-applies the trust and inline policy, and removes any other policy found on the role.

### Step 2.6: Create the role alias

> **Where:** workstation · **Account:** lab · **Needs:** Step 2.5 · **Done when:** the script ends without an error

- **Run:** `workstation/5_create_role-alias.sh`
- **Does:** creates the IoT role alias `GreengrassV2TokenExchangeRoleAlias`, the name devices use to ask for the device role. An existing alias is left as it is.

### Step 2.7: Create the device IoT policy

> **Where:** workstation · **Account:** lab · **Needs:** Step 2.6 · **Done when:** the script ends without an error

- **Run:** `workstation/6_create_iot-core-device-policy.sh`
- **Does:** creates the IoT policy `IoTFleetCoreDevicePolicy`, which is attached to each device's own certificate when it enrolls. Every permission is bound to the thing that certificate is attached to, so a device can connect, publish and subscribe only as itself, receive only its own secure-tunnel notifications, and use only the fleet role alias. If the policy exists and differs, the script adds a new default version and prunes the oldest non-default one at the five-version limit. Re-run it after a repository update changes the policy.

### Step 2.8: Create the deployment rings

> **Where:** workstation · **Account:** lab · **Needs:** Step 2.7 · **Done when:** the script ends without an error

- **Run:** `workstation/7_create_iot-deployment-groups.sh`
- **Does:** creates the IoT thing groups used as deployment rings, two for each service in the registry (`mgt-station/services/`). Base gets `Base-Canary` and `Base-Prod`; every device belongs to exactly one Base ring and, if it runs a workload service, one ring of that service. Existing groups are left unchanged; re-run it after you register a new service.
- **Next:** Part 3.

---

## Part 3: The management station

Do these steps in order. Each one says which machine it runs on: the **workstation** or the **management station**. The management station is not a development machine: **never install compilers, `cmake`, `-dev` packages or other build tools on it.**

Steps in this part: **3.1** host and SSH · **3.2** clone · **3.3** `station.env` · **3.4** install · **3.5** the station's AWS access · **3.6** your account and the endpoints.

### Management station requirements

- **Host:** a dedicated Ubuntu 24.04 (or Debian 13) server or VM, either an EC2 instance or an on-premises VM. A fresh install is best: `install.sh` sets it up from scratch.
- **Network:**
  - outbound HTTPS to AWS
  - reachable by the edge devices, at first boot and afterwards, on TCP 443, 8443, 8883 and 8884 and UDP 53 and 123. Restrict these to the device networks (`EDGE_NETWORKS`) in your firewall or security group
  - reachable from the workstation by SSH
- **Software `install.sh` installs from the repository** (all prebuilt, nothing compiled here):
  - AWS IoT [`localproxy`](https://github.com/aws-samples/aws-iot-securetunneling-localproxy) in `/usr/local/bin`, installed automatically by `install.sh` from `mgt-station/bin/localproxy` in the repository (prebuilt for Ubuntu 24.04 x86-64)
  - for an on-premises VM only: [`aws_signing_helper`](https://docs.aws.amazon.com/rolesanywhere/latest/userguide/credential-helper.html) in `/usr/local/bin`, installed automatically by `install.sh` from `mgt-station/bin/aws_signing_helper` in the repository (prebuilt for Ubuntu 24.04 x86-64)
- **Software `install.sh` installs for you:** AWS CLI v2 (the official installer, if `aws` is missing), mosquitto, nginx (stream module), dnsmasq, chrony and python3-paho-mqtt.
- **Package updates for the devices:** the station serves none. Devices reach no package archive, directly or through the station; their packages change only through HostUpdate change sets.

### Step 3.1: Prepare the host and SSH access

> **Where:** management station host, then workstation · **Needs:** Part 2 · **Done when:** `ssh <you>@<management-station>` logs in without a password

You set up the management station from the workstation over SSH.

1. Install Ubuntu Server 24.04 on the management station host and create your own administrator account with `sudo` rights (the installer's first user is fine).
2. On the workstation, create an SSH key if you don't have one, and copy it to the management station:

   ```bash
   ssh-keygen -t ed25519                      # press Enter to accept the default file; set a passphrase
   ssh-copy-id <you>@<management-station>     # asks for your password on the management station once
   ssh <you>@<management-station>             # should now log in without a password
   ```

### Step 3.2: Get the repository on the management station

> **Where:** management station · **Needs:** Step 3.1 · **Done when:** `cd iot-fleet` works on the management station

**Get this repository** onto the management station (`git clone https://github.com/joecupano/iot-fleet iot-fleet`, then `cd iot-fleet`). Every later command on the management station runs from this clone. Install nothing else by hand: `install.sh` (Step 3.4) installs AWS CLI v2 and the other tools. Don't run the scripts in `workstation/` here.

### Step 3.3: Create `station.env`

> **Where:** management station (values come from the workstation) · **Needs:** Step 3.2, and `workstation/env.sh` from Step 2.3 · **Done when:** `station.env` has no placeholder values left

In the clone: `cp mgt-station/station.env.example station.env`, then edit it. The example's values (account `111122223333`, `iot-mgmt.example.net`, `192.0.2.x`) are placeholders and must all be replaced. The file holds no secrets. `install.sh` refuses it if it contains AWS access keys or a `EDGE_NETWORKS` of `0.0.0.0/0`.

Keep this file in the clone: it is the master copy. `install.sh` copies it to `/etc/iot-fleet/station.env` on every run, so make later changes here and re-run `install.sh`.

| Setting | Value | Where to get it |
|---|---|---|
| `AWS_REGION`, `ACCOUNT_ID`, `ART_BUCKET`, `TES_ROLE`, `TES_ALIAS`, `DEVICE_POLICY` | the same values as in `workstation/env.sh` | `workstation/env.sh` on the workstation (written by Step 2.3). Copy those lines; do not copy `workstation/env.sh` itself, which also names your `fleet` profile |
| `STATION_HOST` | the management station's own name (or IP), used in its certificates and by administrators. Devices do not use it | your network |
| `STATION_EDGE_IP` | the management station's own address on the edge device network. Devices reach the station only by this IP (it is built into the image); DNS, NTP, enrollment and the TLS pass-through listen here | your network (`ip addr` on the management station) |
| `DEVICE_EXTRA_BUCKETS` (optional) | AWS-owned S3 buckets Greengrass downloads AWS-provided component artifacts from, comma-separated. Leave unset at first; the lab shows the names ([TESTING.md](TESTING.md)) | the SNI log after the first Base deployment |
| `EDGE_NETWORKS` | the networks the edge devices connect from, as comma-separated CIDRs, never `0.0.0.0/0` | your network |
| `STATION_ENROLL_PORT` | `8884`, unless you have a reason to change it | leave as is |
| `CRED_MODE` | `rolesanywhere` (the default), or `ec2` if the management station is an EC2 instance using an instance profile | where it runs; Step 3.5 sets up either |
| `RA_TRUST_ANCHOR_ARN`, `RA_PROFILE_ARN`, `RA_ROLE_ARN` | Roles Anywhere only. **Leave them out of the first run** | printed by Step 3.5 |
| `SUDO_NOPASSWD` | `0` (default) means you type your password for `sudo` when you run `iotctl`; `1` skips it, which is handy in the lab | your policy |

The IoT endpoints are not set here. `iotctl endpoints` looks them up and records them in Step 3.6.

### Step 3.4: Run the installer

> **Where:** management station · **Needs:** Step 3.3 · **Done when:** Roles Anywhere: the run ends with the expected warning. EC2: the run is complete

```bash
sudo mgt-station/install.sh --env station.env
```

- **`CRED_MODE=ec2`:** this run is complete. Continue with Step 3.5 to give the instance its role.
- **`CRED_MODE=rolesanywhere`:** this first run installs everything and creates the management station's Roles Anywhere CA (`/etc/iot-fleet/rolesanywhere-ca.pem`). It ends with a warning that AWS access is not configured yet. That is expected; continue with Step 3.5.

The installer also creates the management station's CAs (keys in `/etc/iot-fleet/private`, root only), publishes the public files that Pi images need in `/etc/iot-fleet/public/` (for the workstation to copy; the station builds no images), issues its certificates, and turns on `iot-fleet-renew-certs.timer`, which renews them automatically before they expire ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#certificates-on-the-management-station)).

Re-running `install.sh` is always safe. It keeps the CAs, keys, tokens and state.

### Step 3.5: Give the station its AWS access

> **Where:** workstation, then management station · **Account:** lab · **Needs:** Step 3.4, and your `aws login` session (Step 2.4) · **Done when:** Roles Anywhere: the second installer run finishes without the warning. EC2: the instance has the `IoTFleetStationRole` instance profile

The station's role `IoTFleetStationRole` carries the least-privilege policy `station.json`: fleet things, certificates from device CSRs, the rings' deployments and jobs, the fleet's components and artifacts, and SSH tunnels to `edge-*` things only. It has no IAM access. You create it from the workstation, because the lab's only person with IAM rights is you.

**Roles Anywhere (an on-premises VM, the default).** AWS trusts the station's own CA, which Step 3.4 created. Only the public CA certificate and three ARNs cross between the machines; no secrets do.

1. **Workstation:** fetch the CA certificate, then create the trust anchor, the role and the profile. The certificate is public (mode 0644), so no `sudo` is needed; `ssh … sudo cat` would not work, because `sudo` can't ask for a password without a terminal.

   ```bash
   scp <you>@<management-station>:/etc/iot-fleet/rolesanywhere-ca.pem ca.pem
   workstation/4_create_aws-resources.sh --station rolesanywhere --ca ca.pem
   ```

   Compare the fingerprint it prints with the one `install.sh` printed. The script creates the trust anchor `iot-fleet-station` from `ca.pem`, renders the role's trust bound to that anchor, creates `IoTFleetStationRole` with its inline policy `IoTFleetStation`, and creates the profile `iot-fleet-station` (1-hour sessions). It ends by printing three lines: `RA_TRUST_ANCHOR_ARN=…`, `RA_PROFILE_ARN=…` and `RA_ROLE_ARN=…`. Re-running it is safe; given a new station's CA, it replaces the trust anchor's certificate.
2. **Management station:** add those three lines to `station.env`, then run the installer again:

   ```bash
   sudo mgt-station/install.sh --env station.env
   ```
   This run writes the AWS configuration for the `iot-fleet` service account and finishes without the warning.

**EC2.** On the workstation, run `workstation/4_create_aws-resources.sh --station ec2`. It creates `IoTFleetStationRole`, trusted by EC2, and its instance profile, and prints the command that attaches the profile to the instance. Attach it, with IMDSv2 required.

### Step 3.6: Add yourself and record the IoT endpoints

> **Where:** management station · **Needs:** Steps 3.4 and 3.5 · **Done when:** `iotctl endpoints` prints the endpoints, which also proves the station's AWS credentials work

```bash
sudo usermod -aG iot-management "$USER"        # your own account on the station
# log out and back in (group membership applies to new logins), then:
iotctl endpoints                               # looks up and records the IoT endpoints
```

`iotctl endpoints` is the first command that uses AWS from the management station, so it also proves the credentials work: the instance profile for `ec2`, or Roles Anywhere after Step 3.5.

`iotctl` always runs as the `iot-fleet` service account and records your account name in its audit log (`iotctl audit`). The lab has one administrator, you; [DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#administrators) shows how the same group would take more.

---

## What next

The management station is ready. In this order:

1. **Build an image and enroll your first Pi** into `Base-Canary`: [DEVICE-SETUP.md](DEVICE-SETUP.md).
2. **Publish and deploy your first releases** to the canary rings, Base first: [RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md#your-first-release). A device enrolled before any deployment exists simply waits, and picks up its rings' deployments as soon as there are some, so either order works.
3. **Exercise the lifecycle:** the [sandbox acceptance sequence](TESTING.md#sandbox-acceptance-sequence-one-pi-and-one-nuc) runs through enrollment, rings, releases, host updates, device actions, rotation, shell access and retirement. Between runs, [reset only the devices](LAB-SETUP.md#reset-between-test-runs).

**After a repository update that changes a policy,** re-run the script that applies it: `workstation/4_create_aws-resources.sh` for the device role and bucket (add `--station …` for the station's role), or `workstation/6_create_iot-core-device-policy.sh` for the device IoT policy.

## Reference: the workstation, and what passes between machines

### What the workstation is for

The workstation is where you **prepare** things: you set up AWS, build device images and component artifacts, and set up the management station over SSH. Its AWS sign-in is your `aws login` session as the lab account's IAM user. Once the management station is running, day-to-day fleet work happens on the management station, not here.

| Function | When | Where documented |
|---|---|---|
| Render the policies and create the lab's AWS resources: device role, artifact bucket, role alias, device IoT policy, rings | once, at the start; again after an update changes a policy | [Part 2](#part-2-aws-setup) |
| Remove the lab's AWS resources, or only its devices, to start a test run again | at a lab reset | [LAB-SETUP.md](LAB-SETUP.md) |
| Connect over SSH to a fresh Ubuntu 24.04 server or VM and turn it into the management station: copy files to it and run the installer there | once per management station | [Part 3](#part-3-the-management-station) |
| Give the management station its AWS access: its role, and for Roles Anywhere a trust anchor made from its public CA certificate | once per management station | [Step 3.5](#step-35-give-the-station-its-aws-access) |
| Build edge images (Pi and NUC), start to finish: pin the Ubuntu base images and Greengrass, create a bundle per platform from the management station's public identity (`workstation/image.sh`), then build each image with `workstation/image/build-image.sh`. The management station takes no part | when the device baseline, a base image, Greengrass or the management station's key, CA or address changes | [DEVICE-SETUP.md](DEVICE-SETUP.md) |
| Write each device's image (Pi card or NUC disk) and its one-time enrollment token (`workstation/write-token.sh`, `workstation/write-tokens.sh`) | for each new device | [DEVICE-SETUP.md](DEVICE-SETUP.md) |
| Build self-contained component artifacts (`workstation/components/build-artifact.sh`) | when a component's bundled programs change | [RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md#extending-the-registry) |
| Edit and test this repository's code (`tests/run.sh`) before the management station picks it up | whenever you change code | [TESTING.md](TESTING.md) |

**What the workstation never does:**

- It never connects to a device. Devices accept connections only from the management station.
- It never runs `iotctl` or holds fleet secrets (the management station's keys, enrollment tokens or device certificates).
- It is never the management station itself. Keep the two machines separate so your personal credentials and the build tools never sit next to the fleet's secrets.

**What the management station never does:** build device images or component artifacts, or hold their build tools. It only publishes the public files the image needs (`/etc/iot-fleet/public/`).

### What passes between the workstation and the management station

Only these items. The enrollment tokens are the only secrets, and they travel only by copy and paste, never in a file:

| Item | Direction | Why |
|---|---|---|
| AWS names from `workstation/env.sh` (region, account ID, bucket names, role names) | workstation → management station | typed into `station.env` (Step 3.3) |
| `rolesanywhere-ca.pem` | management station → workstation | Roles Anywhere only. This is a CA *certificate*: a public file that lets AWS check the management station's identity. Its private key never leaves the management station (Step 3.5) |
| `RA_TRUST_ANCHOR_ARN`, `RA_PROFILE_ARN`, `RA_ROLE_ARN` | workstation → management station | Roles Anywhere only. These are AWS resource names, not passwords (Step 3.5) |
| the management station's public identity: `/etc/iot-fleet/public/` (`station-ca.pem`, `station-key.pub`, `station.conf`, `host-prep.sha256`) | management station → workstation | copied by `workstation/image.sh bundle` as input to the image build, which happens entirely on the workstation ([DEVICE-SETUP.md](DEVICE-SETUP.md)). All public: no private keys |
| enrollment tokens | management station → workstation | **secret**, one per device. Copied from the `iotctl token create` output and pasted into `workstation/write-token.sh` or `workstation/write-tokens.sh` ([DEVICE-SETUP.md](DEVICE-SETUP.md)) |
