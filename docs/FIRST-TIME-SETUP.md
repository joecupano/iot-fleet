# First-time setup

This document takes you from nothing to a working management station, connected to AWS and ready to enroll edge devices (Raspberry Pi and Intel NUC). Do it once, in order.

## How to follow this guide

The guide has five parts and two duties:

- The **AWS account administrator** maintains the Organization, accounts, identities, groups, IAM and policies. All of that is console work (Part 2), done before any script that signs in to AWS.
- The **AWS IoT administrator** maintains the edge devices, their lifecycle and the fixture services through AWS IoT and Greengrass, and may use the AWS CLI (Part 3).

One person can hold both duties in a small lab, through different groups.

Every action is a numbered **Step P.N**: Part *P*, step *N* within it. Each part opens with a list of its steps. Everything else in this repository (the other documents, script messages and tests) refers to steps by the same numbers.

| Part | Where | What you do | Steps |
|---|---|---|---|
| [1. Workstation](#part-1-the-administrator-workstation) | your own machine | install tools, get this repository | 1.1 to 1.3 |
| [2. AWS console setup](#part-2-aws-console-setup-by-hand) | AWS console, by hand, by the **AWS account administrator** | the Organization, accounts, Identity Center, groups, users, permission sets, the device role, buckets, the service control policy, the audit trail and alerts | 2.1 to 2.15 |
| [3. AWS IoT setup](#part-3-aws-iot-setup-scripts) | workstation, scripts, by the **AWS IoT administrator** | sign in from the CLI, check the console setup, create the role alias, the device IoT policy and the rings | 3.1 to 3.6 |
| [4. Management station](#part-4-the-management-station) | management station, and the workstation over SSH | build the server that runs the fleet | 4.1 to 4.6 |
| [5. Track administrator access](#part-5-track-administrator-access) | AWS console | check that administrator sessions raise alerts, and review who holds the access | 5.1 to 5.2 |

When you finish, continue with [What next](#what-next).

**Script file names are not step numbers.** The AWS scripts are named `1_…sh` to `7_…sh`; the steps that run them give each its step number (the table in Part 3 maps them, and `workstation/2_create_folder-n-environment.sh` is Step 2.7).

Setting up a further workstation for a deployment that already exists? Use [ADD-WORKSTATION.md](ADD-WORKSTATION.md) instead of this guide.

Related documents: [SECURITY-MODEL.md](SECURITY-MODEL.md) explains the keys, roles and trust (read it before Part 3 if you want the reasoning), and [TROUBLESHOOTING.md](TROUBLESHOOTING.md) lists errors and fixes.

## The three machines

| Machine | What it is | Who uses it | Holds |
|---|---|---|---|
| **Administrator workstation** | your own Ubuntu laptop, desktop or VM | the IoT administrator, who builds images and sets up the management station | a short-lived `IoTFleetIoTAdministrator` sign-in, build tools, a clone of this repository |
| **Management station** | a dedicated Ubuntu 24.04 server or VM (on-premises or EC2) | administrators, through `iotctl` only | the fleet's secrets and its AWS role. No build tools, no personal AWS credentials |
| **Edge devices (Raspberry Pi, Intel NUC)** | the edge devices in the field | nobody logs in directly | each device's own private key, created on the device |

## Order at a glance

Each row finishes before the next starts.

| Step | Where | What |
|---|---|---|
| 1.1 | workstation | check requirements, install the base tools |
| 1.2 | workstation | clone this repository, run the offline tests |
| 1.3 | workstation | install the image-building tools (can wait until [DEVICE-SETUP.md](DEVICE-SETUP.md)) |
| 2.1 to 2.6 | AWS console (management account), account administrator | root MFA, the Organization (or an existing one), the `IOT-OU` and `IOT-WORKLOADS-OU` units, the fleet member account and any workload accounts, IAM Identity Center, MFA for every sign-in, groups (including `IoTFleetIoTAdmins`), users |
| 2.7 | workstation, no credentials | `workstation/2_create_folder-n-environment.sh`, `workstation/lib/policy.sh render`: the policy text for Steps 2.8 to 2.15 |
| 2.8 to 2.11 | AWS console (management account), account administrator | administrator and people permission sets (including `IoTFleetIoTAdministrator`), assignments, a sign-in check |
| 2.12 to 2.14 | AWS console (fleet account, management account), account administrator | the device role and artifact bucket, the service control policy, the organization trail and alerts; confirm the alert emails |
| 2.15 | AWS console (fleet account) | **EC2 station only:** the station's role and instance profile. Roles Anywhere station: skip, Step 4.5 |
| 3.1 to 3.2 | workstation, IoT administrator | AWS CLI, the `fleet` profile as `IoTFleetIoTAdministrator` |
| 3.3 | workstation | read-only check of the console setup |
| 3.4 to 3.6 | workstation | role alias, device IoT policy, deployment groups |
| 4.1 | management station host, workstation | install Ubuntu Server 24.04, set up SSH from the workstation |
| 4.2 | management station | clone this repository |
| 4.3 | management station | create `station.env` |
| 4.4 | management station | `sudo mgt-station/install.sh --env station.env` |
| 4.5 | workstation, then management station | **on-premises station only:** the station's AWS role with the station's CA, add the `RA_*` lines, run the installer again |
| 4.6 | management station | add administrators, `iotctl endpoints` |
| 5.1 to 5.2 | AWS console | test the administrator-session alert, review who holds administrator access |

---

## Part 1: The administrator workstation

The workstation is where you prepare things: you set up AWS, build device images and component artifacts, and build the management station over SSH. Its AWS sign-in is the IoT administrator's `IoTFleetIoTAdministrator` session (no IAM, Organization or Identity Center access); the account administrator does the console work in a browser. Details are in [Reference: the workstation](#reference-the-workstation-and-what-passes-between-machines).

Steps in this part: **1.1** check requirements and install the base tools · **1.2** get the repository · **1.3** install the image-building tools.

### Step 1.1: Check requirements and install the base tools

- **Operating system:** Ubuntu 24.04 (desktop, server, a VM, or WSL2 on Windows). Other recent Debian-based systems usually work, but the commands here are tested on Ubuntu 24.04.
- **Size of a VM:** **4 GB RAM, 2 or more CPUs and a 60 GB disk** (40 GB at the very least). A workstation that only does the AWS setup runs in much less, but building device images needs about 25 GB free for one platform and 50 GB for both ([DEVICE-SETUP.md](DEVICE-SETUP.md#what-you-need)), and a failed build is expensive to find out about late. The Ubuntu Server installer's default layout (LVM) may allocate only about half the disk to `/`; after installing, check with `df -h /`, and extend it with `sudo lvextend -r -l +100%FREE /dev/ubuntu-vg/ubuntu-lv` if needed. An x86-64 host is best: it runs the Pi image's arm64 chroot through `qemu-user-static`, slowly but correctly.
- **Network:** internet access (AWS, GitHub, Ubuntu package mirrors) and SSH access to the management station. The workstation does not need to be on the device network.
- **A web browser** for the AWS sign-in (IAM Identity Center opens a browser page to approve the login).

First, ensure operating system packages are current:

```bash
sudo apt update && sudo apt upgrade -y
```

Next, install the base tools, which the AWS scripts and `tests/run.sh` use. Most are already on Ubuntu:

```bash
sudo apt install -y git binutils curl unzip openssl python3 openssh-client
```

The AWS CLI is installed by a script in Step 3.1. Do not use the Ubuntu `awscli` package, which is version 1.

### Step 1.2: Get the repository

Clone the repository on the workstation. This clone is **the workstation's clone**; the management station gets its own in Step 4.2. Everything you run on the workstation is in `workstation/`; the management station never runs or installs those files.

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

## Part 2: AWS console setup (by hand)

**Part 2 is the AWS account administrator's duty, and it is all console work.** The account administrator maintains the Organization, the accounts, identities, groups, IAM and policies. Steps 2.1 to 2.6 are signed in as the root user or an existing IAM administrator of the account that becomes the Organization's management account; later steps use the `IoTFleetOrgAdministrator` and `AdministratorAccess` sessions that Steps 2.8 to 2.11 create. Nothing here is done by a script that holds IAM or Organization rights: the only script is Step 2.7, which needs no credentials and only writes the policy text to paste. Every script in Part 3 depends on Part 2.

**A fresh start or an existing Organization.** The steps are written for a fresh start: a standalone AWS account that becomes the Organization's management account. If the fleet joins an AWS Organization that already exists, follow the same steps, and where a step has an **Existing Organization** note, do what the note says instead. In both cases the fleet's own resources are new: the steps assume no fleet resources exist yet. In an existing Organization, Steps 2.1 to 2.6 are done by an existing administrator of the management account, not as the root user.

The workstation scripts only *sign in* to an existing IAM Identity Center. They create no users, no groups, no accounts and no IAM resources. If you skip Part 2, the browser sign-in in Step 3.2 asks for an Identity Center user that does not exist yet.

**The fleet lives in its own AWS account.** You use an AWS Organization with these accounts:

| Account | Organizational unit | Holds | Who signs in |
|---|---|---|---|
| **management account** (the Organization's) | none (under **Root**) | the Organization, IAM Identity Center, the service control policy, the organization trail. No fleet resources | rarely: Organization-level changes only |
| **fleet account** (for example `iot-fleet`), a member | `IOT-OU` (edge infrastructure) | the fleet's IAM roles, bucket, IoT resources and alerts; the management station's role | the management station (its role); people through their permission sets |
| **workload accounts** (optional, for example `iot-workload-<name>`), members | `IOT-WORKLOADS-OU` (edge workloads) | each workload team's own AWS resources. Nothing this repository creates | that workload's administrators (`IoTFleetWorkloadAdmins`) |

**The fleet's region is `us-east-1`.** Every IoT resource and every fleet resource the guide creates (the bucket, the trail, the alerts, AWS IoT and Greengrass, Roles Anywhere) is in `us-east-1`. Only IAM Identity Center may be in another region, if the Organization already has it there.

This split is needed because a service control policy never applies to the management account, so only a member account can be guarded by one. It also keeps fleet administrators out of the Organization itself, and workload administrators out of the fleet account.

**Workloads reach the devices through the service registry, not through AWS.** A workload's software runs on the devices as a registered service. The management station deploys it, using the same path as Base: its own `<Name>-Canary` and `<Name>-Prod` rings, and releases published and deployed by `iotctl` ([RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md#extending-the-registry)). The workload team builds and hands over the release. The IoT administrator registers the service and runs the release through the station. No role in a workload account can deploy to the fleet: the service control policy (Step 2.13) lets only the station's role create deployments, component versions or jobs. Don't create a cross-account deployment role in the fleet account; the policy would deny it anyway. Workload administrators get no assignment on the fleet account.

**How to read the navigation.** Each step starts with the console page to open, then the menu items to click, written like **Settings → Authentication**. In IAM Identity Center, the menu is the left-hand panel. The **region selector** is at the top right of the console. Steps 2.3 to 2.11 only work in the region where you enabled Identity Center (Step 2.3), so check the selector first. AWS renames console items from time to time; if a label differs, pick the nearest match.

Steps in this part: **2.1** management account root user · **2.2** Organization, units and accounts · **2.3** Identity Center · **2.4** MFA · **2.5** groups · **2.6** users · **2.7** render the policies · **2.8** administrator permission sets · **2.9** people permission sets · **2.10** assignments · **2.11** sign-in check · **2.12** device role and artifact bucket · **2.13** service control policy · **2.14** audit trail and alerts · **2.15** EC2 station role (optional).

### Step 2.1: Secure the management account's root user

> **Where:** AWS console, signed in as root · **Account:** management account · **Needs:** nothing · **Done when:** the root user has MFA and no access keys

This is the root user of the account that becomes the Organization's management account. The fleet account is created in Step 2.2 and has its own, separate root user.

1. Go to <https://console.aws.amazon.com>, choose **Root user**, and sign in with the management account's email address.
2. At the top right, click your account name and choose **Security credentials**.
3. Under **Multi-factor authentication (MFA)**, choose **Assign MFA device**, and follow the prompts (a hardware key if you have one).
4. Under **Access keys**, **Delete** any key listed.
5. Store the root credentials offline.

The root user can't be restricted or locked out, so after this setup it's for emergencies only, and any use of it sends an alert (Step 2.14).

**Existing Organization:** don't sign in as root. Ask the management account's owner to confirm that its root user has MFA and no access keys, and do the following steps as an existing administrator of the management account.

### Step 2.2: Create the Organization and fleet account

> **Where:** AWS console · **Account:** management account · **Needs:** Step 2.1 · **Done when:** the Organization lists the management account and the fleet account (in `IOT-OU`), and any workload accounts (in `IOT-WORKLOADS-OU`), each with root MFA

**Create the Organization.** Go to the [AWS Organizations console](https://console.aws.amazon.com/organizations/v2/home) and choose **Create an organization**. Leave **all features** on. The account you are signed in to becomes the **management account**. Optionally rename it `iot-management` under **Account** settings: a name that says its role keeps it apart from the organizational unit and the fleet account. AWS may email a verification link to that account's address: open it.

**Create the fleet account.** In Organizations, open **AWS accounts**, then choose **Add an AWS account → Create an AWS account**. Use the account name `iot-fleet` and an email address no other AWS account uses. Leave the **IAM role name** at its default (`OrganizationAccountAccessRole`).

**Create the organizational unit.** In Organizations, open **AWS accounts**, tick **Root**, and choose **Actions → Create new** under **Organizational unit**. Name it `IOT-OU`, then move `iot-fleet` into it (tick the account, **Actions → Move**). Fleet accounts live in this unit.

**Secure the fleet account's root user.** The fleet account is a separate AWS account, and it has its own root user, tied to the email address you gave it. This is not the root user from Step 2.1. Organizations creates it without a password. Go to <https://console.aws.amazon.com>, choose **Root user**, enter the fleet account's email address, and choose **Forgot password?** to set a password. Then repeat Step 2.1 in this account: assign MFA and delete any access keys. Sign out, then sign back in to the management account for the next steps.

**Existing Organization:**
- Don't create the Organization: it exists. Confirm it has **all features** enabled (Organizations → **Settings**); service control policies need it.
- Create **two** organizational units under **Root**: `IOT-OU` for the edge infrastructure and `IOT-WORKLOADS-OU` for the edge workloads.
- Create `iot-fleet` as above and move it into `IOT-OU`. If the Organization is governed by AWS Control Tower, create accounts through **Account Factory** instead, and register both units with Control Tower first.
- Create each workload account (for example `iot-workload-<name>`) the same way, in `IOT-WORKLOADS-OU`, and secure each account's root user as above. Workload accounts are optional; add them when a workload team needs its own AWS resources.
- Check that existing policies on **Root** or on the parent of the new units allow `us-east-1` (the fleet's only region) and the Identity Center region; a region-restriction service control policy often doesn't.

**`OrganizationAccountAccessRole`** gives full administrator access to the fleet account to anyone in the management account who may assume it. Using it raises no alert (Step 2.14 watches Identity Center sessions only). In an existing Organization, where many people may administer the management account, delete it from the fleet account once Step 2.11 works: open the fleet account as `AdministratorAccess`, then **IAM → Roles →** `OrganizationAccountAccessRole` **→ Delete**. Check first that no existing automation in the Organization uses it.

### Step 2.3: Enable IAM Identity Center

> **Where:** AWS console · **Account:** management account · **Needs:** Step 2.2 · **Done when:** the Identity Center dashboard shows an *organization instance*, and you have noted its region

1. **Choose the region first.** Identity Center lives in one region. It can't be moved, only deleted and recreated. Set the **region selector** (top right) to the region you want people to sign in through. It can differ from the fleet's region, which is always `us-east-1`; on a fresh start, `us-east-1` keeps everything in one region.
2. Go to the [IAM Identity Center console](https://console.aws.amazon.com/singlesignon/home), signed in to the management account, and choose **Enable**.
3. Choose the **organization instance** ("Enable with AWS Organizations"). Do not choose an account instance: it cannot grant access to AWS accounts, so there would be nothing to sign in to. This is from the AWS documentation, so check it if the console offers other options.
4. On the **Dashboard**, note the region and the **AWS access portal URL**. Step 3.2 needs both. The IoT administrator needs them too.

**Existing Organization:** Identity Center is usually enabled already, and its region can't be changed. Don't enable it again: open it in its region, check that it is an *organization instance*, and note the region and the access portal URL. Note the **Identity source** (**Settings → Identity source**). If it is an external identity provider (for example Microsoft Entra ID or Okta), users, groups and MFA are managed there (Steps 2.4 to 2.6). If Identity Center is administered from a delegated administrator account, do Steps 2.5 to 2.10 there. The exception is the assignment on the management account (`IoTFleetOrgAdministrator`, Step 2.10): only the management account can make it.

### Step 2.4: Require MFA at every sign-in

> **Where:** AWS console · **Account:** management account · **Needs:** Step 2.3 · **Done when:** Authentication settings show MFA required at every sign-in

In the IAM Identity Center console, choose **Settings** in the left menu, open the **Authentication** tab, and under **Multi-factor authentication** choose **Configure**. Set:
- **Prompt users for MFA**: **Every time they sign in (always-on)**
- **If a user does not yet have a registered MFA device**: **Require them to register an MFA device at sign in**

Then choose **Save changes**.

**Existing Organization:** this setting applies to every Identity Center user in the Organization, not just to the fleet. Agree on it with the Identity Center's owner before you change it. If it is already on, leave it. With an external identity provider, MFA is enforced by that provider: confirm it requires MFA for the members of the groups in Step 2.5.

### Step 2.5: Create the groups

> **Where:** AWS console · **Account:** management account · **Needs:** Step 2.3 · **Done when:** all five groups exist with exactly these names (six with workload accounts)

In the IAM Identity Center console, choose **Groups** in the left menu, then **Create group**. Enter the **Group name** and choose **Create group**. Repeat for each name in the table:

| Group | Who belongs | Gets |
|---|---|---|
| `IoTFleetAdmins` | the **AWS account administrators**: the person or people doing this setup and making later planned changes | `AdministratorAccess` on the fleet account, as a standing assignment. Every session it starts sends an alert |
| `IoTFleetOrgAdmins` | the account administrators trusted with the Organization itself (one or two people) | `IoTFleetOrgAdministrator` on the management account |
| `IoTFleetIoTAdmins` | the **AWS IoT administrators**: who maintain the devices, their lifecycle and the fixture services | `IoTFleetIoTAdministrator` on the fleet account (Step 2.10) |
| `IoTFleetOperators` | people who watch the fleet in the console | `IoTFleetReadOnly` on the fleet account |
| `IoTFleetBreakGlass` | a small group, ideally not the same people as the operators | `IoTFleetBreakGlass` on the fleet account, for emergencies only |
| `IoTFleetWorkloadAdmins` | the **workload administrators**, only if you created workload accounts in Step 2.2 | `AdministratorAccess` on the workload accounts only. No access to the fleet account or the management account |

`IoTFleetAdmins` are the edge infrastructure administrators and `IoTFleetWorkloadAdmins` the edge workload administrators. Both use the `AdministratorAccess` permission set, but each group is assigned only to its own accounts (Step 2.10), so neither can reach the other's. If different teams own different workloads, make one group per team (for example `IoTFleetWorkloadAdmins-<name>`), each assigned to its own team's accounts only.

**Existing Organization:** with an external identity provider, create these groups there, with exactly these names, and let them sync into Identity Center (SCIM). Then check that they appear under **Groups**. Organization-wide groups that already exist (for example security auditors) stay as they are; the fleet doesn't need its own.

### Step 2.6: Create users

> **Where:** AWS console · **Account:** management account · **Needs:** Step 2.5 · **Done when:** you accepted the invitation email, set a password and registered MFA

1. In the IAM Identity Center console, choose **Users** in the left menu, then **Add user**.
2. Enter a **Username**, **Email address**, **First name** and **Last name** for yourself, and choose **Next**.
3. On the groups page, tick the groups for this user (for the account administrator during setup: `IoTFleetAdmins` and `IoTFleetOrgAdmins`; for the IoT administrator: `IoTFleetIoTAdmins`; in a one-person lab, tick all three), choose **Next**, then **Add user**. Repeat for anyone else.
4. AWS emails each person an invitation. Open yours, accept it, set a password, and register an MFA device when asked.

**Existing Organization:** most people already have a user. Don't create a second one: open **Groups**, open each group from Step 2.5, and choose **Add users to group**. With an external identity provider, add people to the groups there instead.

### Step 2.7: Render the policies

> **Where:** workstation, no AWS credentials · **Account:** none · **Needs:** Steps 1.2, 2.2 and 2.3 (you need the fleet account ID and the Identity Center region) · **Done when:** `workstation/build/policies/` holds the files named in Steps 2.8 to 2.15, and the account administrator has them

The console steps below paste policy text. The repository generates that text, so what you paste is what the tests check. Rendering needs the fleet account ID, the Organization ID and the management account ID (all on the Organizations console), and no AWS credentials. The IoT administrator, or anyone with a clone, runs it and hands the folder to the account administrator. The files hold account IDs and names, no secrets.

```bash
workstation/2_create_folder-n-environment.sh --account <fleet account id> --region us-east-1
workstation/lib/policy.sh render --org-id <o-xxxxxxxxxx> --management-account <management account id> --idc-region <identity center region>
```

The first writes `workstation/env.sh` (the resource names every later script uses; it isn't committed) and renders the fleet-account policies. The second renders again with the Organization-level documents added. Keep `--region us-east-1`: every IoT resource of the fleet is in `us-east-1`. The rendered files, in `workstation/build/policies/`:

| File | Pasted into | Step |
|---|---|---|
| `access-readonly.json`, `access-breakglass.json`, `access-iotadmin.json` | inline policies of the three people permission sets | 2.9 |
| `tes-trust.json`, `tes.json` | the device role's trust policy and its inline policy `IoTFleetTESScoped` | 2.12 |
| `art-bucket.json` | the artifact bucket's policy | 2.12 |
| `fleet-scp.json` | the service control policy `IoTFleetGuardrails` | 2.13 |
| `org-trail-bucket.json` | the organization trail bucket's policy | 2.14 |
| `alert-topic-org-<region>.json`, `alerts/org/<kind>.json` | the management account's alert topics and rules | 2.14 |
| `alert-topic-fleet-<region>.json`, `alerts/fleet/<kind>.json` | the fleet account's alert topics and rules | 2.14 |
| `station.json`, `station-trust-ec2.json` | the station's role (EC2 station: Step 2.15) | 2.15 |
| `station-trust-rolesanywhere.json` | the station's role trust (Roles Anywhere station: Step 4.5, rendered again with `--trust-anchor-arn`) | 4.5 |
| `thing.json` | not for the console: the IoT administrator applies it in Step 3.5 | 3.5 |

### Step 2.8: Create the two administrator permission sets

> **Where:** AWS console · **Account:** management account · **Needs:** Step 2.3 · **Done when:** both permission sets exist with the session lengths given

In the IAM Identity Center console, choose **Multi-account permissions → Permission sets** in the left menu. Look at the list first. A permission set name must be unique, so a set you made in an earlier attempt makes the console say *duplicate*. If a set below already exists, open it and fix its settings instead of creating it again.

**Permission set 1: `AdministratorAccess`.** This is the set `IoTFleetAdmins` (the AWS account administrators) holds on the fleet account. Its name must be exactly `AdministratorAccess`: the service control policy and the alerts match on it.
1. Choose **Create permission set → Predefined permission set → AdministratorAccess**, then **Next**.
2. Leave the name as `AdministratorAccess`. Set **Session duration** to **4 hours**. Step 5.2 suggests a shorter time for later.
3. Choose **Next**, then **Create**.

**Existing Organization:** an `AdministratorAccess` set often exists already. If it does, use it as it is: don't create another one or change its settings, because other teams' assignments use the same set. Check only that it grants the `AdministratorAccess` managed policy. It is shared safely: a set grants nothing until it is assigned to an account, and the service control policy and the fleet alerts only match `AdministratorAccess` sessions in the fleet account. One side effect: the management account's alert (Step 2.14) also fires for every `AdministratorAccess` session in the management account. If the existing set is assigned there, expect those alerts too.

**Permission set 2: `IoTFleetOrgAdministrator`.** This one is for the management account only. Keep it separate, so the fleet account's administrators don't also hold Organization-level access: `AdministratorAccess` must not be assigned on the management account.
1. Choose **Create permission set → Custom permission set**, then **Next**. Don't use *Predefined* again: that flow fixes the name to `AdministratorAccess`.
2. Under **AWS managed policies**, tick **AdministratorAccess** (the policy), then **Next**. The permissions are the same as set 1.
3. Enter the name `IoTFleetOrgAdministrator` and set **Session duration** to **1 hour**. Choose **Next**, then **Create**.

### Step 2.9: Create the three people permission sets

> **Where:** AWS console · **Account:** management account · **Needs:** Steps 2.3 and 2.7 · **Done when:** the three permission sets exist, each with the inline policy from the rendered file

For each row: **Create permission set → Custom permission set → Next**, leave the managed-policy lists empty, open **Inline policy**, paste the whole file (open it in a text editor and copy its contents), choose **Next**, enter the **Permission set name** and **Session duration**, then **Next** and **Create**.

| Name | Session | Inline policy file | Gives |
|---|---|---|---|
| `IoTFleetIoTAdministrator` | 4 hours | `access-iotadmin.json` | the AWS IoT administrator's role (below) |
| `IoTFleetReadOnly` | 8 hours | `access-readonly.json` | viewing fleet things, rings, certificates, deployments, core devices, the `/aws/greengrass/*` logs and CloudTrail event history |
| `IoTFleetBreakGlass` | 1 hour | `access-breakglass.json` | setting certificates INACTIVE or REVOKED, cancelling deployments and jobs, closing tunnels, disabling the station's Roles Anywhere trust anchor or detaching its EC2 instance profile |

**What the IoT administrator can do.** `IoTFleetIoTAdministrator` is the second duty: it maintains the edge devices, their lifecycle and the fixture services through AWS IoT and Greengrass, and may use the AWS CLI. It holds:
- everything in the read-only set;
- the IoT-side setup: create and version the device IoT policy `IoTFleetCoreDevicePolicy`, create the role alias, create the rings (thing groups);
- `iam:PassRole` for the device role `GreengrassV2TokenExchangeRole` to IoT only;
- read access to what the account administrator builds in the console (the roles, the artifact bucket and its contents, the alert rules and topic, the trail, Roles Anywhere), so `workstation/4_verify_console-setup.sh` can compare it with the repository.

It holds no permission to change IAM, S3 settings, Organizations, Identity Center, alerts or trails, and none to deploy, create jobs, issue certificates or open tunnels. The service control policy ([Step 2.13](#step-213-attach-the-service-control-policy)) takes those from everyone but the station role, so the IoT administrator's lifecycle work (enrolling and retiring devices, deploying, publishing service packages, jobs, the opt-in device shell) goes through `iotctl` on the management station. The AWS CLI on the workstation is for the setup and for reading.

One limit: IAM can't restrict `iot:UpdateCertificate` to INACTIVE or REVOKED, so break-glass could also reactivate an INACTIVE certificate. Every break-glass session sends an alert.

### Step 2.10: Assign them to groups, not to users

> **Where:** AWS console · **Account:** management account · **Needs:** Steps 2.5, 2.8 and 2.9 · **Done when:** each assignment appears under AWS accounts

In the IAM Identity Center console, choose **Multi-account permissions → AWS accounts** in the left menu. The page shows the Organization as a tree. An account that sits inside an organizational unit is hidden until you expand **Root** and then the unit. Make each assignment below. For each: tick the account, choose **Assign users or groups**, open the **Groups** tab and tick the group, choose **Next**, tick the permission set, choose **Next**, then **Submit**.

| Tick this account | Group | Permission set |
|---|---|---|
| the **fleet account** (`iot-fleet`) | `IoTFleetAdmins` | `AdministratorAccess` |
| the **fleet account** | `IoTFleetIoTAdmins` | `IoTFleetIoTAdministrator` |
| the **fleet account** | `IoTFleetOperators` | `IoTFleetReadOnly` |
| the **fleet account** | `IoTFleetBreakGlass` | `IoTFleetBreakGlass` |
| the **management account** | `IoTFleetOrgAdmins` | `IoTFleetOrgAdministrator` |
| each **workload account** (in `IOT-WORKLOADS-OU`), if any | `IoTFleetWorkloadAdmins` | `AdministratorAccess` |

Never assign `IoTFleetWorkloadAdmins` to the fleet account. An assignment covers one account, not an organizational unit, so when you add a workload account later, assign the group to it then.

The **management account** is the account you signed in to as root to create the Organization (Step 2.2), or, in an existing Organization, the account that already held it. In the tree it sits directly under **Root**, beside any organizational unit, not inside it. The Organizations console marks it **Management account**, and its account ID is the one shown at the top right of the console when you are signed in to it.

**If the Groups tab is empty,** Identity Center has no groups in this region yet. Check the region selector matches Step 2.3, and that you created the groups under **IAM Identity Center**, not **IAM**.

Assign to the **group**, not to a user. One group then controls who holds each duty. Keep the two duties in different groups: the account administrators (`IoTFleetAdmins`, `IoTFleetOrgAdmins`) and the IoT administrators (`IoTFleetIoTAdmins`) should be different people where you can manage it. Workload administrators (`IoTFleetWorkloadAdmins`) hold neither duty: they reach the devices only through the service registry ([The fleet lives in its own AWS account](#part-2-aws-console-setup-by-hand)).

### Step 2.11: Check the sign-in

> **Where:** browser · **Account:** fleet and management accounts · **Needs:** Steps 2.6 and 2.10 · **Done when:** the access portal lists each account with the permission sets you assigned to your groups

Open your **AWS access portal URL** in a browser (Identity Center **Dashboard**, under **Settings summary**; Step 2.3 noted it). Sign in as your user with the password and MFA from Step 2.6. On the **Accounts** tab, expand each account and confirm it offers the permission sets for your groups.

**The IoT administrator now has what Step 3.2 asks for:** the access portal URL, the Identity Center region and a user in `IoTFleetIoTAdmins`.

### Step 2.12: Create the device role and the artifact bucket

> **Where:** AWS console · **Account:** fleet account, as `AdministratorAccess` (open it from the access portal) · **Needs:** Steps 2.7 and 2.10 · **Done when:** the role and the bucket exist; `workstation/4_verify_console-setup.sh` (Step 3.3) will confirm them

**The Token Exchange role.** Devices never hold AWS keys: each presents its certificate to the IoT credentials provider and receives short-lived credentials for this role. Its inline policy is the complete list of what device software can do in AWS: read fleet component artifacts only, and write only its own Greengrass log streams. Devices have no write access to S3.
1. Open the **IAM** console → **Roles → Create role**. Choose **Custom trust policy**, delete the example, paste `tes-trust.json`, choose **Next**.
2. Add no permissions, choose **Next**, enter the **Role name** `GreengrassV2TokenExchangeRole`, and choose **Create role**.
3. Open the role → **Permissions → Add permissions → Create inline policy**, choose the **JSON** tab, paste `tes.json`, choose **Next**, enter the **Policy name** `IoTFleetTESScoped`, and **Create policy**.

**The artifact bucket.** Component artifacts live here. The station publishes into it; devices only read.
1. Open the **S3** console → **Create bucket**. Use the **region** `us-east-1`, the **Bucket name** `iot-fleet-artifacts-<fleet account id>`, **ACLs disabled**, **Block all public access** on, **Bucket Versioning: Enable**, and **Default encryption: SSE-S3** (Bucket Key enabled).
2. Open the bucket → **Permissions → Bucket policy → Edit**, paste `art-bucket.json`, and **Save**. It refuses non-HTTPS requests and denies writes from the device role.

### Step 2.13: Attach the service control policy

> **Where:** AWS console · **Account:** management account, as `IoTFleetOrgAdministrator` · **Needs:** Steps 2.7 and 2.10 · **Done when:** `IoTFleetGuardrails` shows `IOT-OU` as its only target

1. Open the **Organizations** console → **Policies → Service control policies**. If service control policies are disabled, choose **Enable service control policies**.
2. Choose **Create policy**. Name it `IoTFleetGuardrails`, paste `fleet-scp.json` into the policy editor (replace the example), and choose **Create policy**.
3. Open the policy → **Targets → Attach**, tick the organizational unit `IOT-OU` only, and **Attach policy**. Attaching it to the unit also covers any account you add to the unit later. The policy names only the fleet account's role and resources, so in any other account in `IOT-OU` it just denies starting deployments, jobs and tunnels and issuing certificates, which no other account should do. Never attach it to `IOT-WORKLOADS-OU` or to **Root**.

**Existing Organization:** service control policies are probably enabled already, and other policies may apply through **Root** or a parent unit. Check that:
- `FullAWSAccess` (or the Organization's replacement allow policy) is still attached to `IOT-OU`: a service control policy only takes permissions away, so without an allow policy nothing works.
- No inherited policy denies `us-east-1`, AWS IoT, Greengrass, IAM Roles Anywhere or CloudWatch Logs in the fleet account.
- `IOT-OU` has room for one more policy: a target takes at most five directly attached policies.

What it does:
- **Only `IoTFleetStationRole`** may create deployments or component versions, issue certificates from a CSR, attach IoT policies or thing principals, add things to rings, create jobs, or open tunnels. Nobody else can, including account administrators and the IoT administrator. That is the point: the only way to deploy to, enroll or tunnel into the devices is `iotctl` on the management station. The other ways to get a working device certificate (creating keys and certificates, registering certificates, provisioning templates, registration tasks) are denied the same way.
- **Only an `AdministratorAccess` session** (the account administrator) may stop or change the fleet account's `iot-fleet-access-*` rules and its `iot-fleet-access-alerts` topic.
- The fleet account **can't leave the Organization**.

Stop actions (deactivating certificates, cancelling deployments, closing tunnels, disabling the station's access) aren't denied, so break-glass works with or without the management station. The policy doesn't cover the device role, its role alias or the device IoT policy: an administrator session can still change what devices may do in AWS, but not run code on them.

### Step 2.14: Set up the audit trail and the alerts

> **Where:** AWS console · **Account:** management account as `IoTFleetOrgAdministrator`, then fleet account as `AdministratorAccess` · **Needs:** Steps 2.7 and 2.10 · **Done when:** you confirmed every subscription email, and `workstation/4_verify_console-setup.sh` (Step 3.3) reports the trail and the alerts

**The organization trail** (management account). It records every account in the Organization, including the fleet account, and member accounts can't stop it.
1. **S3** → **Create bucket** named `iot-fleet-org-cloudtrail-<management account id>`, region `us-east-1`, **Block all public access** on, **Default encryption: SSE-S3**. Then **Permissions → Bucket policy → Edit**, paste `org-trail-bucket.json`, **Save**.
2. Set the **region selector** to **`us-east-1`**. A trail's home region is the region it is created in, and `org-trail-bucket.json` only accepts log files from `iot-fleet-org-trail` in `us-east-1`. A trail created in another region can't write to the bucket.
3. **CloudTrail** → **Trails → Create trail**. Name it `iot-fleet-org-trail`, tick **Enable for all accounts in my organization**, choose the existing bucket above, tick **Log file validation**, and keep management events on. Choose **Create trail**. (CloudTrail asks to enable trusted access in Organizations: accept.)

**Existing Organization:** create `iot-fleet-org-trail` even if the Organization already has a trail (for example the one Control Tower makes). It gives the fleet its own record, in a bucket the fleet's account administrators control. Expect a charge: AWS bills every copy of management events after the first, and this trail records every account in the Organization. If CloudTrail is administered from a delegated administrator account, create the trail there, and have that account's administrator apply `org-trail-bucket.json`.

**The alerts.** An SNS topic `iot-fleet-access-alerts` with an email subscription, and EventBridge rules that publish to it. AWS records these events in different regions, so repeat in each region below. Do it once in the **management account** and once in the **fleet account**:

| Account | Regions | Topic policy files | Rule patterns |
|---|---|---|---|
| management (as `IoTFleetOrgAdministrator`) | `us-east-1`, and the Identity Center region if it differs | `alert-topic-org-<region>.json` | `alerts/org/identity-center.json`, `organization.json`, `elevated-session.json`, `root.json` |
| fleet (as `AdministratorAccess`) | `us-east-1` | `alert-topic-fleet-<region>.json` | `alerts/fleet/elevated-session.json`, `root.json` |

In each region:
1. **SNS** → **Topics → Create topic**: type **Standard**, name `iot-fleet-access-alerts`. Open **Edit → Access policy**, replace the policy with the region's `alert-topic-…json`, and **Save changes**.
2. In the topic, **Create subscription**: protocol **Email**, your alert address. **Confirm the email AWS sends** (one per topic). Until you do, no alerts arrive.
3. **EventBridge** → **Rules → Create rule**, on the **default** event bus. Name it `iot-fleet-access-<kind>` (for example `iot-fleet-access-root`). Choose **Rule with an event pattern**, **Event source: Other**, **Creation method: Custom pattern (JSON editor)**, and paste that kind's pattern file. Target: **SNS topic** `iot-fleet-access-alerts`. Leave the target's input as the matched event. **Create rule**.

What each rule watches:

| Rule | Account | Fires on |
|---|---|---|
| `iot-fleet-access-identity-center` | management | assignments created or deleted, permission sets created, changed or deleted, group membership changes |
| `iot-fleet-access-organization` | management | service control policies created, changed, attached or detached; SCPs turned off; delegated administrators registered or removed; accounts moved or removed |
| `iot-fleet-access-elevated-session` | both | anyone starting an `AdministratorAccess`, `IoTFleetBreakGlass` or `IoTFleetOrgAdministrator` session in that account |
| `iot-fleet-access-root` | both | any root user API call or console sign-in in that account |

**Existing Organization:** the two management-account rules watch the whole Organization, not just the fleet. `iot-fleet-access-identity-center` fires on every assignment, permission set and group-membership change. `iot-fleet-access-organization` fires on every service control policy change and every account move. In a busy Organization, send the management-account topics to an address that expects that volume. Keep the fleet account's topics on the fleet's own alert address.

### Step 2.15: Create the station's role (EC2 station only)

> **Where:** AWS console · **Account:** fleet account, as `AdministratorAccess` · **Needs:** Steps 2.7 and 2.10 · **Done when:** the role exists and its instance profile is attached to the station's instance. **Roles Anywhere station (the default): skip this; Step 4.5 does it with the station's CA**

1. **IAM** → **Roles → Create role**, **Trusted entity type: AWS service**, **Use case: EC2**. Add no permissions. Name it `IoTFleetStationRole`. The console creates an instance profile of the same name.
2. Open the role → **Trust relationships → Edit trust policy**, paste `station-trust-ec2.json`, **Update policy**.
3. **Permissions → Add permissions → Create inline policy**, **JSON** tab, paste `station.json`, name it `IoTFleetStation`, **Create policy**. It has no IAM access, no policy authoring, and SSH tunnels to `edge-*` only.
4. Attach the instance profile to the station's EC2 instance, with IMDSv2 required.

---

## Part 3: AWS IoT setup (scripts)

Part 3 is the AWS IoT administrator's work. It runs from the administrator workstation under the permission set `IoTFleetIoTAdministrator`: no `AdministratorAccess`, no Organization access, and no IAM, S3, alert or trail changes. A test checks that none of these scripts makes such a change. You run it **once**, after the account administrator finished Part 2. The management station and the devices get their own short-lived credentials ([Part 4](#part-4-the-management-station)).

Steps in this part, and the script each one runs:

| Step | Script | What it does |
|---|---|---|
| 3.1 | `workstation/1_install_aws-cli.sh` | installs AWS CLI v2 |
| 3.2 | `workstation/3_configure_credentials.sh` | signs in: the `fleet` profile, as `IoTFleetIoTAdministrator` |
| 3.3 | `workstation/4_verify_console-setup.sh` | read-only check of what the account administrator built |
| 3.4 | `workstation/5_create_role-alias.sh` | the role alias devices use to ask for the device role |
| 3.5 | `workstation/6_create_iot-core-device-policy.sh` | the device IoT policy |
| 3.6 | `workstation/7_create_iot-deployment-groups.sh` | the deployment rings |

(`workstation/2_create_folder-n-environment.sh` is Step 2.7; it needs no sign-in.)

### Before you start Part 3

- **Where:** on the administrator workstation, from your clone of this repository (Step 1.2), after Part 2. Not AWS CloudShell. Do **not** run these on the management station: it never holds personal credentials, only the least-privilege `IoTFleetStationRole`. The scripts refuse to run there.
- **What you need:** Part 2 finished (the account administrator's console work), `workstation/env.sh` from Step 2.7, the base tools, and a browser for the sign-in in Step 3.2. Nothing here touches a device.
- **Interactive steps:** 3.1 (your `sudo` password) and 3.2 (the browser sign-in). The rest ask nothing: they read `workstation/env.sh` and your `fleet` SSO session. All can be re-run safely. Each stops at the first error. The scripts, and the profile Step 3.2 creates, turn off the AWS CLI pager.

### Step 3.1: Install the AWS CLI

> **Where:** workstation · **Account:** none · **Needs:** Step 1.1 · **Done when:** `aws --version` prints version 2.x

- **Run:** `workstation/1_install_aws-cli.sh`
- **Does:** downloads the official AWS CLI v2 installer for your CPU (x86_64 or aarch64) into a temporary folder, installs or updates it under `/usr/local`, prints `aws --version`, and deletes the temporary files. If `curl` or `unzip` is missing, it installs them with `apt-get` first.
- **Asks:** your `sudo` password. Nothing else.
- **Changes in AWS:** nothing. It does not need AWS credentials.

### Step 3.2: Sign in from the workstation

> **Where:** workstation, with a browser · **Account:** fleet · **Needs:** **Part 2** (you accepted the Identity Center invitation and are in `IoTFleetIoTAdmins`) and Step 3.1 · **Done when:** the script prints the fleet account ID with `sts get-caller-identity`

- **Run:** `workstation/3_configure_credentials.sh`
- **Does:** runs `aws configure sso --profile fleet` to create a CLI profile named `fleet` that uses IAM Identity Center and signs in to the **fleet account** as `IoTFleetIoTAdministrator`. It opens your browser for you to approve the login, then runs `aws sts get-caller-identity` to prove the credentials work. If the `fleet` profile already exists, it only logs in again (`aws sso login`).
- **Changes in AWS:** nothing. It only writes `~/.aws/config` and a short-lived token cache on your workstation.
- **If the browser asks for an identity you don't have:** Part 2 isn't finished. The page wants an Identity Center *user* (not an IAM user or the root user). Steps 2.5, 2.6 and 2.10 create it.
- **Your CLI is this profile, and only this one.** There are no personal access keys and no second profile. Use the AWS CLI for reading and for these scripts. Anything that starts something on a device goes through `iotctl`; the service control policy denies it to a CLI session.

**Where to find the answers to the script's prompts:**

| Prompt | What to enter | Where to find it |
|---|---|---|
| SSO session name | any name you like, for example `fleet`. It labels the login session on your workstation only | you choose it |
| SSO start URL | the **AWS access portal URL**, like `https://d-xxxxxxxxxx.awsapps.com/start` | IAM Identity Center console → **Dashboard**, under *Settings summary*. The account administrator gives it to you |
| SSO region | the region where IAM Identity Center is enabled | top right of the IAM Identity Center console, and under **Settings** |
| SSO registration scopes | press Enter to accept the default | none needed |
| *(browser opens)* | sign in as your user and approve the request. Then choose the **fleet account** and `IoTFleetIoTAdministrator` | your invitation email set the password and MFA |
| CLI default client Region | `us-east-1`, the fleet's region. This is separate from the SSO region. Enter a region, don't leave it blank. Keep it the same as `AWS_REGION` in `workstation/env.sh` | you choose it |
| CLI default output format | `json` | you choose it |

The session lasts as long as the permission set's session duration (4 hours). When a later command fails with `Token has expired`, run `aws sso login --profile fleet`.

**Running on a VM, VDI, or over SSH (no local browser):** the normal flow opens a browser and waits for a `localhost` callback that the browser can't deliver when the CLI runs on a remote machine. Add `--use-device-code`:

```bash
workstation/3_configure_credentials.sh --use-device-code
aws sso login --profile fleet --use-device-code      # later re-logins
```

The CLI prints a URL and a short code. Open the URL in a browser on any machine, enter the code and approve.

### Step 3.3: Check the console setup

> **Where:** workstation · **Account:** fleet · **Needs:** Steps 2.12, 2.14 and 3.2 · **Done when:** the script ends with `the console setup matches this checkout`

- **Run:** `workstation/4_verify_console-setup.sh`
- **Does:** compares the fleet account with the policies the checkout renders. It checks the Token Exchange role (trust policy, inline policy, and that it has no other policies), the artifact bucket (public access block, encryption, versioning, bucket policy), the alert rules and topics in `us-east-1` (pattern, enabled, a confirmed email subscription), and that an organization trail is logging. It prints `ok` or `FAIL` per check and changes nothing: every call is a read.
- **If it reports FAIL:** send the output to the account administrator, who fixes the console and pastes the named file again. Re-run until it passes. It also stops if the profile is signed in to a different account than `ACCOUNT_ID`.
- **Not checked here:** the service control policy, the permission sets, the management account's trail and alerts. They are in the management account, which the IoT administrator can't read. The account administrator checks them in the console.
- **Later:** after the management station is installed, run it with `--station` to check the station's role and Roles Anywhere trust anchor and profile (Step 4.5).

### Step 3.4: Create the role alias

> **Where:** workstation · **Account:** fleet · **Needs:** Step 3.3 · **Done when:** the script ends without an error

- **Run:** `workstation/5_create_role-alias.sh`
- **Does:** creates the IoT role alias `GreengrassV2TokenExchangeRoleAlias`, the name devices use to ask for the device role from Step 2.12. Your permission set lets you pass that one role to IoT and nothing else.
- **Asks:** nothing. **Creates in AWS:** one IoT role alias. Existing: left as is.

### Step 3.5: Create the device IoT policy

> **Where:** workstation · **Account:** fleet · **Needs:** Step 3.4 · **Done when:** the script ends without an error

- **Run:** `workstation/6_create_iot-core-device-policy.sh`
- **Does:** creates the IoT policy `IoTFleetCoreDevicePolicy`, which is attached to each device's own certificate when it enrolls. Every permission is bound to the thing that certificate is attached to, so a device can connect, publish and subscribe only as itself, receive only its own secure-tunnel notifications, and use only the fleet role alias. If the policy exists and differs, it adds a new default version and prunes the oldest non-default version at the five-version limit.
- **Owner:** the IoT administrator owns this policy. Changing what devices may do in AWS is an IoT-side change; re-run this script after a repository update changes the policy.
- **Asks:** nothing. **Creates in AWS:** one IoT policy, attached to nothing yet.

### Step 3.6: Create the deployment rings

> **Where:** workstation · **Account:** fleet · **Needs:** Step 3.5 · **Done when:** the script ends without an error

- **Run:** `workstation/7_create_iot-deployment-groups.sh`
- **Does:** creates the IoT thing groups used as deployment rings, two for each service in the registry (`mgt-station/services/`). Base gets `Base-Canary` and `Base-Prod`; every device belongs to exactly one Base ring and, if its service isn't Base, one ring of that service. Existing groups are left unchanged.
- **Asks:** nothing. **Creates in AWS:** empty thing groups, tagged `fleet=iot-fleet`.
- **Next:** Part 4. A Roles Anywhere station's role is created in Step 4.5; an EC2 station's was created in Step 2.15.

---

## Part 4: The management station

Do these steps in order. Each one says which machine it runs on: the **workstation** or the **management station**. The management station is not a development machine: **never install compilers, `cmake`, `-dev` packages or other build tools on it.**

Steps in this part: **4.1** host and SSH · **4.2** clone · **4.3** `station.env` · **4.4** install · **4.5** Roles Anywhere handoff (on-premises only) · **4.6** administrators and endpoints.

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

### Step 4.1: Prepare the host and SSH access

> **Where:** management station host, then workstation · **Needs:** Parts 2 and 3 (Step 2.15 too, if EC2) · **Done when:** `ssh <you>@<management-station>` logs in without a password

You set up the management station from the workstation over SSH.

1. Install Ubuntu Server 24.04 on the management station host and create your own administrator account with `sudo` rights (the installer's first user is fine).
2. On the workstation, create an SSH key if you don't have one, and copy it to the management station:

   ```bash
   ssh-keygen -t ed25519                      # press Enter to accept the default file; set a passphrase
   ssh-copy-id <you>@<management-station>     # asks for your password on the management station once
   ssh <you>@<management-station>             # should now log in without a password
   ```

### Step 4.2: Get the repository on the management station

> **Where:** management station · **Needs:** Step 4.1 · **Done when:** `cd iot-fleet` works on the management station

**Get this repository** onto the management station (`git clone https://github.com/joecupano/iot-fleet iot-fleet`, then `cd iot-fleet`). Every later command on the management station runs from this clone. Install nothing else by hand: `install.sh` (Step 4.4) installs AWS CLI v2 and the other tools. Don't run the scripts in `workstation/` here.

### Step 4.3: Create `station.env`

> **Where:** management station (values come from the workstation) · **Needs:** Step 4.2, and `workstation/env.sh` from Step 2.7 · **Done when:** `station.env` has no placeholder values left

In the clone: `cp mgt-station/station.env.example station.env`, then edit it. The example's values (account `111122223333`, `iot-mgmt.example.net`, `192.0.2.x`) are placeholders and must all be replaced. The file holds no secrets. `install.sh` refuses it if it contains AWS access keys or a `EDGE_NETWORKS` of `0.0.0.0/0`.

Keep this file in the clone: it is the master copy. `install.sh` copies it to `/etc/iot-fleet/station.env` on every run, so make later changes here and re-run `install.sh`.

| Setting | Value | Where to get it |
|---|---|---|
| `AWS_REGION`, `ACCOUNT_ID`, `ART_BUCKET`, `TES_ROLE`, `TES_ALIAS`, `DEVICE_POLICY` | the same values as in `workstation/env.sh` | `workstation/env.sh` on the administrator's workstation (written by Step 2.7). Copy those lines; do not copy `workstation/env.sh` itself, which also holds your SSO profile |
| `STATION_HOST` | the management station's own name (or IP), used in its certificates and by administrators. Devices do not use it | your network |
| `STATION_EDGE_IP` | the management station's own address on the edge device network. Devices reach the station only by this IP (it is built into the image); DNS, NTP, enrollment and the TLS pass-through listen here | your network (`ip addr` on the management station) |
| `DEVICE_EXTRA_BUCKETS` (optional) | AWS-owned S3 buckets Greengrass downloads AWS-provided component artifacts from, comma-separated. Leave unset at first; the lab shows the names ([TESTING.md](TESTING.md)) | the SNI log after the first Base deployment |
| `EDGE_NETWORKS` | the networks the edge devices connect from, as comma-separated CIDRs, never `0.0.0.0/0` | your network |
| `STATION_ENROLL_PORT` | `8884`, unless you have a reason to change it | leave as is |
| `CRED_MODE` | `rolesanywhere` (the default), or `ec2` if the management station is an EC2 instance using an instance profile | where it runs; it must match the form you use: Step 2.15 (EC2) or Step 4.5 (Roles Anywhere) |
| `RA_TRUST_ANCHOR_ARN`, `RA_PROFILE_ARN`, `RA_ROLE_ARN` | Roles Anywhere only. **Leave them out of the first run** | printed by Step 4.5 |
| `SUDO_NOPASSWD` | `0` (default) means administrators type their password for `sudo`; `1` skips it | your policy |

The IoT endpoints are not set here. `iotctl endpoints` looks them up and records them in Step 4.6.

### Step 4.4: Run the installer

> **Where:** management station · **Needs:** Step 4.3 · **Done when:** Roles Anywhere: the run ends with the expected warning. EC2: the run is complete

```bash
sudo mgt-station/install.sh --env station.env
```

- **`CRED_MODE=ec2`:** this run is complete. Make sure the instance profile from Step 2.15 is attached to the instance, then go to Step 4.6.
- **`CRED_MODE=rolesanywhere`:** this first run installs everything and creates the management station's Roles Anywhere CA (`/etc/iot-fleet/rolesanywhere-ca.pem`). It ends with a warning that AWS access is not configured yet. That is expected; continue with Step 4.5.

The installer also creates the management station's CAs (keys in `/etc/iot-fleet/private`, root only), publishes the public files that Pi images need in `/etc/iot-fleet/public/` (for the workstation to copy; the station builds no images), issues its certificates, and turns on `iot-fleet-renew-certs.timer`, which renews them automatically before they expire ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#certificates-on-the-management-station)).

Re-running `install.sh` is always safe. It keeps the CAs, keys, tokens and state.

### Step 4.5: Roles Anywhere handoff (on-premises VM only)

> **Where:** workstation, then management station · **Account:** fleet · **Needs:** Step 4.4 · **Done when:** the second installer run finishes without the warning

The station's role was deferred until now because its trust needs the CA that Step 4.4 created. Only the public CA certificate and three ARNs cross between the machines; no secrets do. The role is IAM, so the **account administrator** creates it in the console; the IoT administrator fetches the CA and checks the result.

1. **Workstation:** fetch the CA certificate. The file is public (mode 0644), so no `sudo` is needed. `ssh … sudo cat` does not work here, because `sudo` cannot ask for a password without a terminal. Give it to the account administrator.

   ```bash
   scp <you>@<management-station>:/etc/iot-fleet/rolesanywhere-ca.pem ca.pem
   openssl x509 -in ca.pem -noout -fingerprint -sha256      # compare with the fingerprint install.sh printed
   ```
   **Account administrator, fleet account as `AdministratorAccess`:**
   1. **IAM → Roles Anywhere** (under *Access management*) → **Create a trust anchor**. Name `iot-fleet-station`, **Certificate authority source: External certificate bundle**, paste the contents of `ca.pem`. Create it, open it, and compare the certificate's SHA-256 fingerprint with the one `install.sh` printed. Note its ARN.
   2. Render the trust policy: `workstation/lib/policy.sh render --trust-anchor-arn <trust anchor ARN>` (add the `--org-id` and `--management-account` options if you used them in Step 2.7). The file is `station-trust-rolesanywhere.json`.
   3. **IAM → Roles → Create role → Custom trust policy**, paste `station-trust-rolesanywhere.json`, add no permissions, name it `IoTFleetStationRole`. Then **Add permissions → Create inline policy → JSON**, paste `station.json`, name it `IoTFleetStation`.
   4. **Roles Anywhere → Create a profile**. Name `iot-fleet-station`, role `IoTFleetStationRole`, session duration 1 hour. Note its ARN.
   5. Give the IoT administrator the trust anchor ARN, the profile ARN and the role ARN (`arn:aws:iam::<fleet account id>:role/IoTFleetStationRole`).

   **IoT administrator:** `workstation/4_verify_console-setup.sh --station` confirms the role, its policies, the trust anchor and the profile. The trust anchor must be enabled and hold this station's CA.
2. **Management station:** add the three `RA_*` lines to `station.env` (`RA_TRUST_ANCHOR_ARN`, `RA_PROFILE_ARN`, `RA_ROLE_ARN`), then run the installer again:

   ```bash
   sudo mgt-station/install.sh --env station.env
   ```
   This run writes the AWS configuration for the `iot-fleet` service account and finishes without the warning.

### Step 4.6: Add administrators and record the IoT endpoints

> **Where:** management station · **Needs:** Step 4.4 (and 4.5 for on-premises) · **Done when:** `iotctl endpoints` prints the endpoints, which also proves the station's AWS credentials work

```bash
sudo usermod -aG iot-management alice          # root: each administrator, with their own account
# alice logs out and back in (group membership applies to new logins), then:
iotctl endpoints                               # as alice: looks up and records the IoT endpoints
```

`iotctl endpoints` is the first command that uses AWS from the management station, so it also proves the credentials work: the instance profile for `ec2`, or Roles Anywhere after Step 4.5.

Adding and removing administrators later is covered in [DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#administrators).

---

## Part 5: Track administrator access

Do this once the management station works (Step 4.6). Day-to-day work happens through `iotctl` on the management station, which never uses Identity Center. Administrator access to the fleet account is a **standing assignment**: members of `IoTFleetAdmins` hold `AdministratorAccess` and sign in when they need it. Access is tracked, not gated: there is no request or approval step. What makes it safe is that you always know when it was used:

- Every `AdministratorAccess` session in the fleet account sends an `iot-fleet-access-elevated-session` alert (Step 2.14).
- Every assignment change in Identity Center, every Organization policy change and every `IoTFleetOrgAdministrator` session sends an alert from the management account (Step 2.14).
- The organization trail records all of it, and only an `AdministratorAccess` session can change the fleet account's alerts; the organization trail can't be changed from the fleet account.
- Even an administrator can't deploy to the devices or issue their certificates: the service control policy leaves that to the management station. The IoT administrator holds no IAM or Organization permission at all.

Steps in this part: **5.1** test the alert · **5.2** review who holds administrator access. Reference sections follow ([the management account](#the-management-account), [administrator access for later changes](#administrator-access-for-later-changes), [break-glass](#break-glass-when-the-management-station-is-down)).

### Step 5.1: Test the administrator-session alert

> **Where:** browser · **Account:** fleet · **Needs:** Step 2.14 (alert emails confirmed), Step 4.6 · **Done when:** an `iot-fleet-access-elevated-session` alert email arrived after you signed in as an administrator

1. Open the AWS access portal URL (Step 2.3) and sign in.
2. Open `AdministratorAccess` on the fleet account (**Management console**), then close it.
3. Within a few minutes an alert email arrives from the fleet account's `iot-fleet-access-alerts` topic. If it doesn't, check that you confirmed the subscription emails in Step 2.14, and look in the spam folder.

### Step 5.2: Review who holds administrator access

> **Where:** AWS console · **Account:** management · **Needs:** Step 5.1 · **Done when:** you know who is in `IoTFleetAdmins` and `IoTFleetOrgAdmins`, and chose a session length

1. **Keep the groups small.** In the IAM Identity Center console, open **Groups**, then `IoTFleetAdmins` and `IoTFleetOrgAdmins`, and check that only the people who need the access are members. Repeat this review from time to time.
2. **Choose a session length.** Step 2.8 set `AdministratorAccess` to 4 hours. A shorter time means more sign-ins but a shorter life for a stolen session. To change it, open **Permission sets → AdministratorAccess → Edit** and set the duration. Optional.
3. **Know what an unexpected alert means.** Expect an email for each session and each assignment change. Alerts you didn't expect are the ones to investigate: check who signed in, then remove the person from the group or use [break-glass](#break-glass-when-the-management-station-is-down) if a certificate or deployment is at risk.

### The management account

`IoTFleetOrgAdministrator` is a standing assignment for the small `IoTFleetOrgAdmins` group. It's needed only for Organization-level changes: editing the service control policy, the organization trail and the management account's alerts, the permission sets, and new accounts. Keep that group to one or two people, keep its sessions at 1 hour, and keep fleet work out of it. It isn't assigned on the fleet account, but because Identity Center lives in the management account, its holders *could* assign themselves fleet access. They can't hide it: the assignment sends an `iot-fleet-access-identity-center` alert, the session in the fleet account sends an `iot-fleet-access-elevated-session` alert, and the organization trail records both. Every `IoTFleetOrgAdministrator` session and Organization policy change sends an alert too. The root user isn't part of any routine procedure.

### Administrator access for later changes

- **Account administrator, fleet account** (a policy changed in an update: render again and paste the new file; a new or replaced Roles Anywhere CA, or a second management station: Step 4.5; undoing a break-glass action): sign in to the fleet account through the access portal as `AdministratorAccess` and make the change in the console. Each session sends an alert. Afterwards the IoT administrator re-runs `workstation/4_verify_console-setup.sh`.
- **Account administrator, Organization** (the service control policy, permission sets, the organization trail): a member of `IoTFleetOrgAdmins`, in the console as `IoTFleetOrgAdministrator`.
- **IoT administrator** (the device IoT policy, role alias, rings): `aws sso login --profile fleet`, then the Part 3 scripts. Re-run `workstation/6_create_iot-core-device-policy.sh` after an update changes the device policy.

Even with `AdministratorAccess` or as the IoT administrator, the service control policy stops anyone but the management station from deploying or issuing device certificates. Fleet operations always go through `iotctl`.

### Break-glass, when the management station is down

Members of `IoTFleetBreakGlass` sign in to the AWS access portal and choose `IoTFleetBreakGlass`. Each session sends an alert and lasts at most 1 hour. They can:
- deactivate or revoke a device certificate (IoT Core → Security → Certificates)
- cancel a deployment (IoT Greengrass → Deployments)
- close a tunnel
- cut off the management station's AWS access: disable the Roles Anywhere trust anchor `iot-fleet-station`, or detach the instance profile `IoTFleetStationRole` from its EC2 instance

Nothing in break-glass can deploy, issue or grant anything, and the service control policy doesn't block these stop actions. Undoing a break-glass action, such as re-enabling the trust anchor, needs `AdministratorAccess` ([above](#administrator-access-for-later-changes)).

---

## What next

The management station is ready. In this order:

1. **Build an image and enroll your first Pi** into `Base-Canary`: [DEVICE-SETUP.md](DEVICE-SETUP.md).
2. **Publish and deploy your first releases** to the canary rings, Base first: [RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md#your-first-release). A device enrolled before any deployment exists simply waits, and picks up its rings' deployments as soon as there are some, so either order works.

## Reference: the workstation, and what passes between machines

### What the workstation is for

The workstation is where you **prepare** things: you set up AWS, build device images and component artifacts, and set up the management station over SSH. Its AWS sign-in is the IoT administrator's `IoTFleetIoTAdministrator` session (no IAM, Organization or Identity Center access); the account administrator does the console work in a browser. Once the management station is running, day-to-day fleet work happens on the management station, not here.

| Function | When | Where documented |
|---|---|---|
| Render the policy text the account administrator pastes into the console, check the console setup (read-only), and as the IoT administrator create the role alias, device IoT policy and rings | once, at the start; afterwards for planned changes | [Parts 2 and 3](#part-2-aws-console-setup-by-hand), [Part 5](#part-5-track-administrator-access) |
| Connect over SSH to a fresh Ubuntu 24.04 server or VM and turn it into the management station: copy files to it and run the installer there | once per management station | [Part 4](#part-4-the-management-station) |
| Roles Anywhere only: fetch the management station's public CA certificate, for the account administrator to register in AWS | once per management station | [Step 4.5](#step-45-roles-anywhere-handoff-on-premises-vm-only) |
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
| AWS names from `workstation/env.sh` (region, account ID, bucket names, role names) | workstation → management station | typed into `station.env` (Step 4.3) |
| `rolesanywhere-ca.pem` | management station → workstation | Roles Anywhere only. This is a CA *certificate*: a public file that lets AWS check the management station's identity. Its private key never leaves the management station (Step 4.5) |
| `RA_TRUST_ANCHOR_ARN`, `RA_PROFILE_ARN`, `RA_ROLE_ARN` | workstation → management station | Roles Anywhere only. These are AWS resource names, not passwords (Step 4.5) |
| the management station's public identity: `/etc/iot-fleet/public/` (`station-ca.pem`, `station-key.pub`, `station.conf`, `host-prep.sha256`) | management station → workstation | copied by `workstation/image.sh bundle` as input to the image build, which happens entirely on the workstation ([DEVICE-SETUP.md](DEVICE-SETUP.md)). All public: no private keys |
| enrollment tokens | management station → workstation | **secret**, one per device. Copied from the `iotctl token create` output and pasted into `workstation/write-token.sh` or `workstation/write-tokens.sh` ([DEVICE-SETUP.md](DEVICE-SETUP.md)) |
