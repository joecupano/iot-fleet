# First-time setup

This document takes you from nothing to a working management station, connected to AWS and ready to onboard edge devices. Do it once, in order.

**Scope.** It covers setting up the AWS services and building the management station. Preparing the administrator's own machine (installing tools, signing in to AWS), building device images and writing tokens to devices are out of scope: edge devices are assumed to meet the requirements in [ONBOARDING.md](ONBOARDING.md#device-requirements), and that document covers approving them.

## How to follow this guide

The guide has four parts. Every action is a numbered **Step P.N**: Part *P*, step *N* within it. Each part opens with a list of its steps, and each step opens with a status line that says where it runs, what must be finished first, and how you know it worked. Everything else in this repository (the other documents, script messages and tests) refers to steps by the same numbers.

| Part | Where | What you do | Steps |
|---|---|---|---|
| [1. AWS console setup](#part-1-aws-console-setup-by-hand) | AWS console, by hand | the Organization, accounts, Identity Center, groups, users, permission sets | 1.1 to 1.9 |
| [2. AWS resources](#part-2-aws-resources-scripts) | an administrator machine, scripts in `aws/` | create the fleet's roles, policies, rings, guardrails and alerts | 2.1 to 2.8 |
| [3. Management station](#part-3-the-management-station) | management station, and your machine over SSH | build the server that runs the fleet | 3.1 to 3.6 |
| [4. Track administrator access](#part-4-track-administrator-access) | AWS console | check that administrator sessions raise alerts, and review who holds the access | 4.1 to 4.2 |

When you finish, continue with [What next](#what-next).

**Script file names are not step numbers.** The AWS scripts in `aws/` are named `3_…sh` to `9_…sh`, and `aws/setup-org.sh` has no number. Part 2 gives each one a step number; the table in Part 2 maps them.

Related documents: [SECURITY-MODEL.md](SECURITY-MODEL.md) explains the keys, roles and trust (read it before Part 2 if you want the reasoning), and [TROUBLESHOOTING.md](TROUBLESHOOTING.md) lists errors and fixes.

## The machines

| Machine | What it is | Who uses it | Holds |
|---|---|---|---|
| **Administrator machine** | any Linux shell with a clone of this repository and the AWS CLI v2 | the person setting up AWS and the management station | your personal AWS sign-in (short-lived). Not set up by this guide |
| **Management station** | a dedicated Ubuntu 24.04 server or VM (on-premises or EC2) | administrators, through `iotctl` only | the fleet's secrets and its AWS role. No build tools, no personal AWS credentials |
| **Edge devices (Raspberry Pi, Intel NUC)** | the edge devices in the field | nobody logs in directly | each device's own private key, created on the device. Assumed to be ready: see [ONBOARDING.md](ONBOARDING.md#device-requirements) |

## Order at a glance

Each row finishes before the next starts.

| Step | Where | What |
|---|---|---|
| 1.1 to 1.9 | AWS console (management account) | root MFA, the Organization and the fleet member account, IAM Identity Center, MFA for every sign-in, groups, users, administrator permission sets, a sign-in check |
| 2.1 | administrator machine | `aws/env.sh` |
| 2.2 | administrator machine (management account) | permission sets for people, the service control policy, the organization trail, management-account alerts; confirm the alert emails |
| 2.3 to 2.5 | administrator machine (fleet account) | device role and alias, device IoT policy, deployment rings |
| 2.6 | administrator machine (fleet account) | the station's AWS role. **Roles Anywhere (default): skip, it runs in Step 3.5. EC2 station: now** |
| 2.7 | administrator machine (fleet account) | fleet-account alerts; confirm the alert emails |
| 2.8 | administrator machine | check the result offline |
| 3.1 | management station host | install Ubuntu Server 24.04, set up SSH |
| 3.2 | management station | clone this repository |
| 3.3 | management station | create `station.env` |
| 3.4 | management station | `sudo mgt-station/install.sh --env station.env` |
| 3.5 | administrator machine, then management station | **Roles Anywhere (default):** the station's AWS role with the station's CA, add the `RA_*` lines, run the installer again |
| 3.6 | management station | add administrators, `iotctl endpoints` |
| 4.1 to 4.2 | AWS console | test the administrator-session alert, review who holds administrator access |

---
## Part 1: AWS console setup (by hand)

**Do all of Part 1 before any script.** These are one-time steps in the AWS console, signed in as the root user or an existing IAM administrator of the account that becomes the Organization's management account. They are done by hand because they are about accounts and people: sign-in, MFA and group membership. They are not fleet resources, and every script in Part 2 depends on them. These steps assume a fresh start: an AWS account with no fleet resources in it.

The scripts in `aws/` only *sign in* to an existing IAM Identity Center. They create no users, no groups and no accounts. If you skip Part 1, the sign-in for the `fleet` and `fleet-org` profiles has no Identity Center user to use.

**The fleet lives in its own AWS account.** You use an AWS Organization with two accounts:

| Account | Holds | Who signs in |
|---|---|---|
| **management account** (the Organization's) | the Organization, IAM Identity Center, the service control policy, the organization trail. No fleet resources | rarely: Organization-level changes only |
| **fleet account** (for example `iot-fleet`), a member | everything Steps 2.3 to 2.7 create; the management station's role | the management station (its role); people through their permission sets |

This split is needed because a service control policy never applies to the management account, so only a member account can be guarded by one. It also keeps fleet administrators out of the Organization itself.

**How to read the navigation.** Each step starts with the console page to open, then the menu items to click, written like **Settings → Authentication**. In IAM Identity Center, the menu is the left-hand panel. The **region selector** is at the top right of the console. Steps 1.3 to 2.9 only work in the region where you enabled Identity Center (Step 1.3), so check the selector first. AWS renames console items from time to time; if a label differs, pick the nearest match.

Steps in this part: **2.1** root user · **2.2** Organization and accounts · **2.3** Identity Center · **2.4** MFA · **2.5** groups · **2.6** users · **2.7** permission sets · **2.8** assignments · **2.9** check.

### Step 1.1: Secure the root user

> **Where:** AWS console, signed in as root · **Account:** management account · **Needs:** nothing · **Done when:** the root user has MFA and no access keys

1. Go to <https://console.aws.amazon.com>, choose **Root user**, and sign in with the account's email address.
2. At the top right, click your account name and choose **Security credentials**.
3. Under **Multi-factor authentication (MFA)**, choose **Assign MFA device**, and follow the prompts (a hardware key if you have one).
4. Under **Access keys**, **Delete** any key listed.
5. Store the root credentials offline.

The root user can't be restricted or locked out, so after this setup it's for emergencies only, and any use of it sends an alert (`aws/setup-org.sh`).

### Step 1.2: Create the Organization and the fleet account

> **Where:** AWS console · **Account:** management account · **Needs:** Step 1.1 · **Done when:** the Organization lists the management account and the fleet account, each with root MFA

**Create the Organization.** Go to the [AWS Organizations console](https://console.aws.amazon.com/organizations/v2/home) and choose **Create an organization**. Leave **all features** on. The account you are signed in to becomes the **management account**. AWS may email a verification link to that account's address: open it.

**Create the fleet account.** In Organizations, open **AWS accounts**, then choose **Add an AWS account → Create an AWS account**. Use the account name `iot-fleet` and an email address no other AWS account uses. Leave the **IAM role name** at its default (`OrganizationAccountAccessRole`).

**Secure the new account's root user.** Go to <https://console.aws.amazon.com>, choose **Root user**, enter the new account's email address, and choose **Forgot password?** to set one. Then repeat Step 1.1 in that account (MFA, no access keys). Sign out, then sign back in to the management account for the next steps.

### Step 1.3: Enable IAM Identity Center

> **Where:** AWS console · **Account:** management account · **Needs:** Step 1.2 · **Done when:** the Identity Center dashboard shows an *organization instance*, and you have noted its region

1. **Choose the region first.** Identity Center lives in one region. It can't be moved, only deleted and recreated. Set the **region selector** (top right) to the region you want people to sign in through. It can differ from the region you deploy the fleet into.
2. Go to the [IAM Identity Center console](https://console.aws.amazon.com/singlesignon/home), signed in to the management account, and choose **Enable**.
3. Choose the **organization instance** ("Enable with AWS Organizations"). Do not choose an account instance: it cannot grant access to AWS accounts, so there would be nothing to sign in to. This is from the AWS documentation, so check it if the console offers other options.
4. On the **Dashboard**, note the region and the **AWS access portal URL**. Keep both: your AWS CLI profiles need them.

### Step 1.4: Require MFA at every sign-in

> **Where:** AWS console · **Account:** management account · **Needs:** Step 1.3 · **Done when:** Authentication settings show MFA required at every sign-in

In the IAM Identity Center console, choose **Settings** in the left menu, open the **Authentication** tab, and under **Multi-factor authentication** choose **Configure**. Set:
- **Prompt users for MFA**: **Every time they sign in (always-on)**
- **If a user does not yet have a registered MFA device**: **Require them to register an MFA device at sign in**

Then choose **Save changes**.

### Step 1.5: Create the groups

> **Where:** AWS console · **Account:** management account · **Needs:** Step 1.3 · **Done when:** all four groups exist with exactly these names

In the IAM Identity Center console, choose **Groups** in the left menu, then **Create group**. Enter the **Group name** and choose **Create group**. Repeat for each name in the table (`aws/setup-org.sh` looks up the first three by name):

| Group | Who belongs | Gets |
|---|---|---|
| `IoTFleetAdmins` | the person or people doing this setup and making later planned changes | `AdministratorAccess` on the fleet account, as a standing assignment. Every session it starts sends an alert |
| `IoTFleetOperators` | people who watch the fleet in the console | `IoTFleetReadOnly` on the fleet account (`aws/setup-org.sh`) |
| `IoTFleetBreakGlass` | a small group, ideally not the same people as the operators | `IoTFleetBreakGlass` on the fleet account (`aws/setup-org.sh`), for emergencies only |
| `IoTFleetOrgAdmins` | one or two people trusted with the Organization itself | `IoTFleetOrgAdministrator` on the management account |

### Step 1.6: Create users

> **Where:** AWS console · **Account:** management account · **Needs:** Step 1.5 · **Done when:** you accepted the invitation email, set a password and registered MFA

1. In the IAM Identity Center console, choose **Users** in the left menu, then **Add user**.
2. Enter a **Username**, **Email address**, **First name** and **Last name** for yourself, and choose **Next**.
3. On the groups page, tick the groups for this user (for yourself during setup: `IoTFleetAdmins` and `IoTFleetOrgAdmins`), choose **Next**, then **Add user**. Repeat for anyone else.
4. AWS emails each person an invitation. Open yours, accept it, set a password, and register an MFA device when asked.

### Step 1.7: Create the two administrator permission sets

> **Where:** AWS console · **Account:** management account · **Needs:** Step 1.3 · **Done when:** both permission sets exist with the session lengths given

In the IAM Identity Center console, choose **Multi-account permissions → Permission sets** in the left menu. Look at the list first. A permission set name must be unique, so a set you made in an earlier attempt makes the console say *duplicate*. If a set below already exists, open it and fix its settings instead of creating it again.

**Permission set 1: `AdministratorAccess`.** This is the set `IoTFleetAdmins` holds on the fleet account. Its name must be exactly `AdministratorAccess`: the scripts and the service control policy match on it.
1. Choose **Create permission set → Predefined permission set → AdministratorAccess**, then **Next**.
2. Leave the name as `AdministratorAccess`. Set **Session duration** to **4 hours**: long enough for the setup without a new login. Step 4.2 suggests a shorter time for later.
3. Choose **Next**, then **Create**.

**Permission set 2: `IoTFleetOrgAdministrator`.** This one is for the management account only. Keep it separate, so fleet administrators don't also hold Organization-level access: the fleet's `AdministratorAccess` must not be assigned there (`aws/setup-org.sh` warns if it is).
1. Choose **Create permission set → Custom permission set**, then **Next**. Don't use *Predefined* again: that flow fixes the name to `AdministratorAccess`, and the console says *permission set with name AdministratorAccess already exists*.
2. Under **AWS managed policies**, tick **AdministratorAccess** (the policy), then **Next**. The permissions are the same as set 1.
3. Enter the name `IoTFleetOrgAdministrator` and set **Session duration** to **1 hour**. Choose **Next**, then **Create**.

The list now shows both `AdministratorAccess` (4 hours) and `IoTFleetOrgAdministrator` (1 hour).

### Step 1.8: Assign them to groups, not to users

> **Where:** AWS console · **Account:** management account · **Needs:** Steps 1.5 to 2.7 · **Done when:** each assignment appears under AWS accounts

In the IAM Identity Center console, choose **Multi-account permissions → AWS accounts** in the left menu. The page shows the Organization as a tree. An account that sits inside an organizational unit (for example `iot-fleet` inside an organizational unit) is hidden until you expand **Root** and then the unit. Make both assignments below. For each: tick the account, choose **Assign users or groups**, open the **Groups** tab and tick the group, choose **Next**, tick the permission set, choose **Next**, then **Submit**.

| Tick this account | Group | Permission set |
|---|---|---|
| the **fleet account** (`iot-fleet`) | `IoTFleetAdmins` | `AdministratorAccess` |
| the **management account** | `IoTFleetOrgAdmins` | `IoTFleetOrgAdministrator` |

The **management account** is the account you signed in to as root to create the Organization (Step 1.2). It has its own account name, not "management account". In the tree it sits directly under **Root**, beside any organizational unit, not inside it. The Organizations console (**AWS accounts**) marks it **Management account**, and its account ID is the one shown at the top right of the console when you are signed in to it.

**If the Groups tab is empty,** Identity Center has no groups in this region yet. Check the region selector matches Step 1.3, and that you created the groups under **IAM Identity Center**, not **IAM**. Otherwise go back and finish Steps 1.5 and 2.6 first.

Assign to the **group**, not to your user. One group then controls who holds the access, and `aws/setup-org.sh` warns if it finds `AdministratorAccess` assigned directly to a user. Your user gets both sets because Step 1.6 put it in both groups.

### Step 1.9: Check it

> **Where:** browser · **Account:** fleet and management accounts · **Needs:** Steps 1.6 to 2.8 · **Done when:** the access portal lists the fleet account with `AdministratorAccess` and the management account with `IoTFleetOrgAdministrator`

Open your **AWS access portal URL** in a browser. It is on the Identity Center **Dashboard**, under **Settings summary** (Step 1.3 noted it). Sign in as your user with the password and MFA from Step 1.6. On the **Accounts** tab, expand each account and confirm that `iot-fleet` offers `AdministratorAccess` and the management account offers `IoTFleetOrgAdministrator`.

**You now have what the AWS CLI profiles need:** the AWS access portal URL and the Identity Center region. Part 2 starts from profiles `fleet` and `fleet-org` set up with them.

---

## Part 2: AWS resources (scripts)

The AWS setup, also called the bootstrap, is a handful of numbered scripts plus one organization-level script, `aws/setup-org.sh`. Together they create what the fleet needs in AWS: the device role, the device policy, the deployment rings, access for people, a guardrail policy and alerts. You run them **once**, signed in as an AWS administrator. Administrator access to the fleet account stays with the `IoTFleetAdmins` group, and every administrator session sends an alert ([Part 4](#part-4-track-administrator-access)). The management station and the devices get their own short-lived credentials. Operators get read-only access, and a small group gets emergency-stop access.

### Before you start Part 2

- **Where:** an administrator machine with a clone of this repository, the AWS CLI v2, and two IAM Identity Center profiles: `fleet` (the fleet account, `AdministratorAccess`) and `fleet-org` (the management account, `IoTFleetOrgAdministrator`). Setting those up is outside this guide; sign in with `aws sso login --profile fleet` (add `--use-device-code` without a local browser) and the same for `fleet-org`. Do **not** run the scripts on the management station: it never holds administrator credentials, only the least-privilege `IoTFleetStationRole` that Step 2.6 creates. The scripts refuse to run there.
- **What you need:** Part 1 finished and both profiles working (`aws sts get-caller-identity --profile fleet`). Give each profile a default region (the fleet region), never a blank one.
- **Order:** do Step 2.1, then **2.2 (`aws/setup-org.sh`) before 2.3**: it needs `aws/env.sh` from Step 2.1 to know the fleet account, and Steps 2.3 onwards then run under its guardrails.
- **Step 2.6 depends on how the management station gets its AWS role.** With **IAM Roles Anywhere (the default)**, skip it: it needs the station's own CA certificate, which the station creates when it is installed. Step 3.5 runs it. On **EC2 (the option)**, run it now, then continue to Part 3.
- **Step 2.7 doesn't depend on the management station.** Run it after Step 2.5 (or 2.6), before Part 3, so the alerts are working while you build the station.
- **Interactive steps:** none. Steps 2.2 and 2.7 take the alert email address as an argument. The rest ask nothing: they read `aws/env.sh` and your `fleet` session. All can be re-run safely. Each stops at the first error.

### Step 2.1: Create `aws/env.sh`

> **Where:** administrator machine · **Account:** fleet · **Needs:** Part 1 and the `fleet` profile signed in · **Done when:** `aws/env.sh` exists and `source aws/env.sh` prints no error

- **Run:** `aws/3_create_folder-n-environment.sh`
- **Does:** creates the working folders in `aws/` (`iam/`, `iot/`, `releases/`, `build/`, and `ssh/` with mode 0700) and writes `aws/env.sh`, which holds the resource names every later script uses: the `fleet` profile, the region (default `us-east-1`), your account ID (looked up with `aws sts get-caller-identity`), the token-exchange role and alias names, and the device policy name. An existing `aws/env.sh` is kept unless you pass `--force`.
- **Asks:** nothing. To use a region other than `us-east-1`, run `export AWS_REGION=<region>` before this script, or edit `aws/env.sh`.
- **Changes in AWS:** nothing (read-only identity and Organization lookups).
- **Refuses** if the `fleet` profile signs in to the Organization's management account, or to an account that isn't in an Organization. Point the `fleet` profile at the fleet account. Steps 2.1 and 2.7 both check this.
- **Note:** `aws/env.sh` is not committed to Git, because it contains your account ID.

### Step 2.2: Apply the organization controls

> **Where:** administrator machine · **Account:** management (it reads the fleet account from `aws/env.sh`) · **Needs:** Step 2.1, both profiles signed in, and the groups from Step 1.5 · **Done when:** the script prints `Done`, and you confirmed the subscription email

- **Run:** `aws/setup-org.sh --alert-email you@example.com` (use your real address)
- **In short:** it creates two permission sets, a guardrail policy on the fleet account, an organization CloudTrail trail and four alert rules, all in the management account. It takes a minute or two. Look for `Done` at the end, then confirm the subscription emails (one per region). Until you do, no alerts arrive. These are the **management account's** alerts: Step 2.7 sends a second, separate set for the fleet account, so expect two sets of confirmation emails.

Run it now, after Step 2.1 and before Step 2.3. It needs both profiles signed in: `fleet` (the fleet account, through `aws/env.sh`) and `fleet-org` (the management account). Every change it makes is in the **management account**; it only reads `aws/env.sh` to learn the fleet account. Don't `export AWS_PROFILE=fleet-org`: it refuses, because `aws/env.sh` must resolve the fleet account through `fleet`.

- **Checks first, and stops before changing anything if one fails:** `fleet-org` is the Organization's management account; the fleet account is an active member of it and isn't the management account; IAM Identity Center has the groups `IoTFleetAdmins`, `IoTFleetOperators` and `IoTFleetBreakGlass`.
- **Permission sets** in IAM Identity Center, each assigned to its group **on the fleet account**:

  | Permission set | Group | Session | Allows |
  |---|---|---|---|
  | `IoTFleetReadOnly` | `IoTFleetOperators` | 8 hours | viewing fleet things, rings, certificates, deployments, core devices, the `/aws/greengrass/*` logs and CloudTrail event history |
  | `IoTFleetBreakGlass` | `IoTFleetBreakGlass` | 1 hour | setting certificates INACTIVE or REVOKED, cancelling deployments, closing tunnels, disabling the station's Roles Anywhere trust anchor or detaching its EC2 instance profile |

  Neither can deploy, publish components, issue certificates, open tunnels, or change IAM or policies. One limit: IAM can't restrict `iot:UpdateCertificate` to INACTIVE or REVOKED, so break-glass could also reactivate an INACTIVE certificate. Every break-glass session sends an alert. The policies are generated from `aws/env.sh` into `aws/build/policies/access-readonly.json` and `access-breakglass.json`. You can read them offline with `aws/lib/policy.sh render` (Step 2.8).
- **Service control policy `IoTFleetGuardrails`**, attached to the fleet account only (it turns on SCPs in the Organization first if they're off). Generated into `aws/build/policies/fleet-scp.json`:
  - **only `IoTFleetStationRole`** may create deployments or component versions, issue certificates from a CSR, attach IoT policies or thing principals, add things to rings, create jobs, or open tunnels. Administrators can't either, which is the point: the only way to deploy to, enroll or tunnel into the devices is through `iotctl` on the management station. The other ways to get a working device certificate (creating or registering certificates, the older policy-attach call, bulk and fleet provisioning) and taking over an open tunnel are denied to everyone; the station doesn't use them.
  - It doesn't cover what an administrator legitimately changes in Steps 2.3 and 3.7: the device role, its role alias and the device IoT policy. An administrator session can still widen what devices may do in AWS, but not run code on them.
  - **only an `AdministratorAccess` session** may stop or change `iot-fleet-account-trail`, the `iot-fleet-access-*` rules or the `iot-fleet-access-alerts` topic in the fleet account.
  - the fleet account **can't leave the Organization** (which would shed the policy).

  Stop actions (deactivating certificates, cancelling deployments, closing tunnels, disabling the station's access) aren't denied, so break-glass works with or without the management station.
- **CloudTrail:** an **organization trail** `iot-fleet-org-trail`, writing to a new private, encrypted bucket `iot-fleet-org-cloudtrail-<management account>`, with log file validation. It records every account in the Organization, including the fleet account, and member accounts can't stop it. It turns on CloudTrail's trusted access in Organizations for this. An existing logging multi-region trail in the management account is used instead.
- **Alerts** in the management account: an SNS topic `iot-fleet-access-alerts` with an email subscription, and four EventBridge rules:

  | Rule | Fires on |
  |---|---|
  | `iot-fleet-access-identity-center` | assignments created or deleted, permission sets created, changed or deleted, group membership changes (made from the management account) |
  | `iot-fleet-access-organization` | service control policies created, changed, attached or detached; SCPs turned off; delegated administrators registered or removed; accounts moved or removed |
  | `iot-fleet-access-elevated-session` | anyone starting an `IoTFleetOrgAdministrator` session in the management account |
  | `iot-fleet-access-root` | any root user API call or console sign-in in the management account |

  AWS records these events in different regions, so the topic and rules are created in `us-east-1`, the Identity Center region and the fleet region (once each, if they're the same).
- **Reports:** how `AdministratorAccess` is assigned on the fleet account (warning if it's assigned directly to a user), a warning if it's assigned on the management account.
- **Asks:** nothing. Afterwards, **confirm the subscription email** AWS sends to that address, one per region. Until you do, no alerts arrive.
- **Options:** `--profile <name>` if your management-account profile isn't `fleet-org`. `--fleet-account <id>` names the fleet account directly, so the `fleet` profile isn't used: needed when you re-run it without fleet-account access. It reads the Identity Center region from that profile; set `IDC_REGION=<region>` to override.
- **Re-running:** safe. Existing objects are kept and the policies are applied again. Re-running sends Identity Center and Organization alerts, because the policies are written again. That's expected, and it's a useful test that alerts arrive.

### Step 2.3: Create the device role and role alias

> **Where:** administrator machine · **Account:** fleet · **Needs:** Step 2.2 · **Done when:** the script ends without an error

- **Run:** `aws/5_create-token-exchange-role-n-alias.sh`
- **Does:** creates the IAM role `GreengrassV2TokenExchangeRole`, which the devices use to obtain short-lived AWS credentials from their certificates. Its inline policy `IoTFleetTESScoped` is the complete list of what device software can do in AWS: write only its own Greengrass log streams, and read AWS-owned component artifacts only from buckets you list in `DEVICE_EXTRA_BUCKETS`. Devices have no write access to S3. It then creates the IoT role alias `GreengrassV2TokenExchangeRoleAlias` (credentials last 1 hour), which is the name devices use to ask for that role.
- **Asks:** nothing.
- **Creates in AWS:** one IAM role with one inline policy, and one IoT role alias.

### Step 2.4: Create the device IoT policy

> **Where:** administrator machine · **Account:** fleet · **Needs:** Step 2.3 · **Done when:** the script ends without an error

- **Run:** `aws/6_create_iot-core-device-policy.sh`
- **Does:** creates the IoT policy `IoTFleetCoreDevicePolicy`, which is attached to each device's own certificate when it enrolls. Every permission is bound to the thing that certificate is attached to, so a device can connect, publish and subscribe only as itself, receive only its own secure-tunnel notifications, and use only the fleet role alias. If the policy exists and differs, it adds a new default version and prunes the oldest non-default version when the limit of 5 is reached.
- **Asks:** nothing.
- **Creates in AWS:** one IoT policy. It is attached to nothing yet.

### Step 2.5: Create the deployment rings

> **Where:** administrator machine · **Account:** fleet · **Needs:** Step 2.4 · **Done when:** the script ends without an error

- **Run:** `aws/7_create_iot-deployment-groups.sh`
- **Does:** creates the IoT thing groups used as deployment rings, two for each service in the registry (`mgt-station/services/`).
  - Base gets `Base-Canary` and `Base-Prod`.
  - Every device belongs to exactly one Base ring.
  - Existing groups are left unchanged.
- **Asks:** nothing.
- **Creates in AWS:** empty thing groups, tagged `fleet=iot-fleet`.
- **Next:** Roles Anywhere (default): **skip Step 2.6 and go to Step 2.7.** EC2 option: Step 2.6.

### Step 2.6: Create the management station's AWS role

> **Decide first: how will the management station get its AWS role?**
>
> - **IAM Roles Anywhere (the default, for any VM or server): SKIP this step and go to Step 2.7.** The step needs the station's own CA certificate, which doesn't exist until you install the station in Part 3. **Step 3.5 runs this script for you.** Nothing is missing if you skip it now.
> - **On EC2 (the option):** do this step now.

> **Where:** administrator machine · **Account:** fleet · **Needs:** Step 2.5. **Roles Anywhere (default): skip; Step 3.5 does it. EC2 option: do it now** · **Done when:** EC2: the script prints a reminder to attach `IoTFleetStationProfile` to the instance. Roles Anywhere: nothing to do now

- **Run:** `aws/8_create_station-role.sh ec2` or `aws/8_create_station-role.sh rolesanywhere ca.pem`
- **Does:** creates the IAM role `IoTFleetStationRole` with the least-privilege policy `aws/build/policies/station.json` (no IAM access, no policy authoring, and SSH tunnels to `edge-*` only). It then lets the management station obtain short-lived credentials for that role. Which form you run depends on where the management station lives:
  - **`ec2`:** creates the instance profile `IoTFleetStationProfile`. Afterwards, attach it to the management station's EC2 instance, with IMDSv2 required (the script prints a reminder).
  - **`rolesanywhere ca.pem`:** for an on-premises VM. `ca.pem` stands for the path to the management station's CA certificate file; type the real path, without angle brackets (bash treats `<` as a redirect). The script checks that the file is a CA certificate, creates the IAM Roles Anywhere trust anchor `iot-fleet-station` from it, and creates the profile `iot-fleet-station`. It then prints three lines, `RA_TRUST_ANCHOR_ARN`, `RA_PROFILE_ARN` and `RA_ROLE_ARN`, which you put into `station.env` on the management station. **Run this only in Step 3.5**, after the management station is installed, because the CA certificate comes from the management station.
- **Asks:** nothing. It takes the CA certificate path as an argument, not as a prompt.
- **Creates in AWS:** one IAM role with one inline policy, plus either an instance profile or a trust anchor and profile. No access keys are created.

### Step 2.7: Create the fleet-account alerts

> **Where:** administrator machine · **Account:** fleet · **Needs:** Step 2.5 (or 2.6) · **Done when:** you confirmed the subscription email

- **Run:** `aws/9_create_access-controls.sh --alert-email you@example.com` (use your real address)
- **Does:** sets up, in the **fleet account**, the alerts that make any elevated session there visible. Who may sign in, and with what, was set by `aws/setup-org.sh`.
  - **CloudTrail:** EventBridge only sees API calls while a trail records them. The organization trail from `aws/setup-org.sh` covers the fleet account, and the script uses it. Without it, an existing logging multi-region trail is used, or the script creates `iot-fleet-account-trail`, writing to a new private, encrypted bucket `iot-fleet-cloudtrail-<account>`, with log file validation.
  - **Alerts:** an SNS topic `iot-fleet-access-alerts` with an email subscription, and two EventBridge rules:

    | Rule | Fires on |
    |---|---|
    | `iot-fleet-access-elevated-session` | anyone starting an `AdministratorAccess` session or an `IoTFleetBreakGlass` session in the fleet account |
    | `iot-fleet-access-root` | any root user API call or console sign-in in the fleet account |

    These are created in `us-east-1` and the fleet region (once, if they're the same).
- **Asks:** nothing. It takes the alert address as an argument. Afterwards, **confirm the subscription email** AWS sends to that address, one per region. This is a different topic from the management account's, so it sends its own.
- **Refuses** to run in the management account or in an account outside an Organization.
- **Creates in AWS:** SNS topics and EventBridge rules, and a trail and bucket only if no trail covers the account. The service control policy lets only an `AdministratorAccess` session change these afterwards.
- **Re-running:** safe.

### Step 2.8: Check the result

> **Where:** administrator machine · **Account:** none · **Needs:** Steps 2.3 to 2.7 · **Done when:** the rendered policies read as expected

Run `aws/lib/policy.sh render` to write every policy this part uses, including the two permission-set policies and the service control policy, to `aws/build/policies/` and read them offline. It needs no AWS access.

---

## Part 3: The management station

Do these steps in order. Each one says which machine it runs on: the **administrator machine** or the **management station**. The management station is not a development machine: **never install compilers, `cmake`, `-dev` packages or other build tools on it.**

Steps in this part: **3.1** host and SSH · **3.2** clone · **3.3** `station.env` · **3.4** install · **3.5** Roles Anywhere handoff (on-premises only) · **3.6** administrators and endpoints.

### Management station requirements

- **Host:** a dedicated Ubuntu 24.04 (or Debian 13) server or VM, either an EC2 instance or an on-premises VM. A fresh install is best: `install.sh` sets it up from scratch.
- **Network:**
  - outbound HTTPS to AWS
  - reachable by the edge devices, at first boot and afterwards, on TCP 443, 8443, 8883 and 8884 and UDP 53 and 123. Restrict these to the device networks (`EDGE_NETWORKS`) in your firewall or security group
  - reachable from the administrator machine by SSH
- **Software `install.sh` installs from the repository** (all prebuilt, nothing compiled here):
  - AWS IoT [`localproxy`](https://github.com/aws-samples/aws-iot-securetunneling-localproxy) in `/usr/local/bin`, installed automatically by `install.sh` from `mgt-station/bin/localproxy` in the repository (prebuilt for Ubuntu 24.04 x86-64)
  - for an on-premises VM only: [`aws_signing_helper`](https://docs.aws.amazon.com/rolesanywhere/latest/userguide/credential-helper.html) in `/usr/local/bin`, installed automatically by `install.sh` from `mgt-station/bin/aws_signing_helper` in the repository (prebuilt for Ubuntu 24.04 x86-64)
- **Software `install.sh` installs for you:** AWS CLI v2 (the official installer, if `aws` is missing), mosquitto, nginx (stream module), dnsmasq, chrony and python3-paho-mqtt.
- **Package updates for the devices:** the station serves none. Devices reach no package archive, directly or through the station.

### Step 3.1: Prepare the host and SSH access

> **Where:** management station host, then administrator machine · **Needs:** Part 2 (Step 2.6 too, if EC2) · **Done when:** `ssh <you>@<management-station>` logs in without a password

You set up the management station from the administrator machine over SSH.

1. Install Ubuntu Server 24.04 on the management station host and create your own administrator account with `sudo` rights (the installer's first user is fine).
2. On the administrator machine, create an SSH key if you don't have one, and copy it to the management station:

   ```bash
   ssh-keygen -t ed25519                      # press Enter to accept the default file; set a passphrase
   ssh-copy-id <you>@<management-station>     # asks for your password on the management station once
   ssh <you>@<management-station>             # should now log in without a password
   ```

### Step 3.2: Get the repository on the management station

> **Where:** management station · **Needs:** Step 3.1 · **Done when:** `cd iot-fleet` works on the management station

**Get this repository** onto the management station (`git clone https://github.com/joecupano/iot-fleet iot-fleet`, then `cd iot-fleet`). Every later command on the management station runs from this clone. Install nothing else by hand: `install.sh` (Step 3.4) installs AWS CLI v2 and the other tools. Don't run the scripts in `aws/` here.

### Step 3.3: Create `station.env`

> **Where:** management station (values come from the administrator machine) · **Needs:** Step 3.2, and `aws/env.sh` from Step 2.1 · **Done when:** `station.env` has no placeholder values left

In the clone: `cp mgt-station/station.env.example station.env`, then edit it. The example's values (account `111122223333`, `iot-mgmt.example.net`, `192.0.2.x`) are placeholders and must all be replaced. The file holds no secrets. `install.sh` refuses it if it contains AWS access keys or a `EDGE_NETWORKS` of `0.0.0.0/0`.

Keep this file in the clone: it is the master copy. `install.sh` copies it to `/etc/iot-fleet/station.env` on every run, so make later changes here and re-run `install.sh`.

| Setting | Value | Where to get it |
|---|---|---|
| `AWS_REGION`, `ACCOUNT_ID`, `TES_ROLE`, `TES_ALIAS`, `DEVICE_POLICY` | the same values as in `aws/env.sh` | `aws/env.sh` on the administrator's administrator machine (written by Step 2.1). Copy those lines; do not copy `aws/env.sh` itself, which also holds your SSO profile |
| `STATION_HOST` | the management station's own name (or IP), used in its certificates and by administrators. Devices do not use it | your network |
| `STATION_EDGE_IP` | the management station's own address on the edge device network. Devices reach the station only by this IP (devices are configured with it); DNS, NTP, enrollment and the TLS pass-through listen here | your network (`ip addr` on the management station) |
| `DEVICE_EXTRA_BUCKETS` (optional) | AWS-owned S3 buckets Greengrass downloads AWS-provided component artifacts from, comma-separated. Leave unset at first; the lab shows the names ([TESTING.md](TESTING.md)) | the SNI log after the first Base deployment |
| `EDGE_NETWORKS` | the networks the edge devices connect from, as comma-separated CIDRs, never `0.0.0.0/0` | your network |
| `STATION_ENROLL_PORT` | `8884`, unless you have a reason to change it | leave as is |
| `CRED_MODE` | `rolesanywhere` (the default), or `ec2` if the management station is an EC2 instance using an instance profile | where it runs; it must match the Step 2.6 form you use |
| `RA_TRUST_ANCHOR_ARN`, `RA_PROFILE_ARN`, `RA_ROLE_ARN` | Roles Anywhere only. **Leave them out of the first run** | printed by Step 3.5 |
| `SUDO_NOPASSWD` | `0` (default) means administrators type their password for `sudo`; `1` skips it | your policy |

The IoT endpoints are not set here. `iotctl endpoints` looks them up and records them in Step 3.6.

### Step 3.4: Run the installer

> **Where:** management station · **Needs:** Step 3.3 · **Done when:** Roles Anywhere: the run ends with the expected warning. EC2: the run is complete

```bash
sudo mgt-station/install.sh --env station.env
```

- **`CRED_MODE=ec2`:** this run is complete. Make sure the instance profile from Step 2.6 is attached to the instance, then go to Step 3.6.
- **`CRED_MODE=rolesanywhere`:** this first run installs everything and creates the management station's Roles Anywhere CA (`/etc/iot-fleet/rolesanywhere-ca.pem`). It ends with a warning that AWS access is not configured yet. That is expected; continue with Step 3.5.

The installer also creates the management station's CAs (keys in `/etc/iot-fleet/private`, root only), publishes the public files that devices need in `/etc/iot-fleet/public/`, issues its certificates, and turns on `iot-fleet-renew-certs.timer`, which renews them automatically before they expire ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#certificates-on-the-management-station)).

Re-running `install.sh` is always safe. It keeps the CAs, keys, tokens and state.

### Step 3.5: Roles Anywhere handoff (on-premises VM only)

> **Where:** administrator machine, then management station · **Account:** fleet · **Needs:** Step 3.4 · **Done when:** the second installer run finishes without the warning

Step 2.6 was deferred until now because it needs the CA that Step 3.4 created. Only the public CA certificate and three ARNs cross between the machines; no secrets do.

1. **Administrator machine:** fetch the CA certificate and run the Step 2.6 script. The file is public (mode 0644), so no `sudo` is needed. `ssh … sudo cat` does not work here, because `sudo` cannot ask for a password without a terminal.

   ```bash
   scp <you>@<management-station>:/etc/iot-fleet/rolesanywhere-ca.pem ca.pem
   aws/8_create_station-role.sh rolesanywhere ca.pem     # prints RA_TRUST_ANCHOR_ARN, RA_PROFILE_ARN, RA_ROLE_ARN
   ```
2. **Management station:** add the three printed `RA_*` lines to `station.env`, then run the installer again:

   ```bash
   sudo mgt-station/install.sh --env station.env
   ```
   This run writes the AWS configuration for the `iot-fleet` service account and finishes without the warning.

### Step 3.6: Add administrators and record the IoT endpoints

> **Where:** management station · **Needs:** Step 3.4 (and 4.5 for on-premises) · **Done when:** `iotctl endpoints` prints the endpoints, which also proves the station's AWS credentials work

```bash
sudo usermod -aG iot-management alice          # root: each administrator, with their own account
# alice logs out and back in (group membership applies to new logins), then:
iotctl endpoints                               # as alice: looks up and records the IoT endpoints
```

`iotctl endpoints` is the first command that uses AWS from the management station, so it also proves the credentials work: the instance profile for `ec2`, or Roles Anywhere after Step 3.5.

Adding and removing administrators later is covered in [DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#administrators).

---

## Part 4: Track administrator access

Do this once the management station works (Step 3.6). Day-to-day work happens through `iotctl` on the management station, which never uses Identity Center. Administrator access to the fleet account is a **standing assignment**: members of `IoTFleetAdmins` hold `AdministratorAccess` and sign in when they need it. Access is tracked, not gated: there is no request or approval step. What makes it safe is that you always know when it was used:

- Every `AdministratorAccess` session in the fleet account sends an `iot-fleet-access-elevated-session` alert (Step 2.7).
- Every assignment change in Identity Center, every Organization policy change and every `IoTFleetOrgAdministrator` session sends an alert from the management account (Step 2.2).
- The organization trail records all of it, and only an `AdministratorAccess` session can change the fleet account's alerts and trail.
- Even an administrator can't deploy to the devices or issue their certificates: the service control policy leaves that to the management station.

Steps in this part: **5.1** test the alert · **5.2** review who holds administrator access. Reference sections follow ([the management account](#the-management-account), [administrator access for later changes](#administrator-access-for-later-changes), [break-glass](#break-glass-when-the-management-station-is-down)).

### Step 4.1: Test the administrator-session alert

> **Where:** browser · **Account:** fleet · **Needs:** Steps 2.2 and 3.10 (alert emails confirmed), Step 3.6 · **Done when:** an `iot-fleet-access-elevated-session` alert email arrived after you signed in as an administrator

1. Open the AWS access portal URL (Step 1.3) and sign in.
2. Open `AdministratorAccess` on the fleet account (**Management console**), then close it.
3. Within a few minutes an alert email arrives from the fleet account's `iot-fleet-access-alerts` topic. If it doesn't, check that you confirmed the subscription emails in Steps 2.2 and 3.10, and look in the spam folder.

### Step 4.2: Review who holds administrator access

> **Where:** AWS console · **Account:** management · **Needs:** Step 4.1 · **Done when:** you know who is in `IoTFleetAdmins` and `IoTFleetOrgAdmins`, and chose a session length

1. **Keep the groups small.** In the IAM Identity Center console, open **Groups**, then `IoTFleetAdmins` and `IoTFleetOrgAdmins`, and check that only the people who need the access are members. Repeat this review from time to time.
2. **Choose a session length.** Step 1.7 set `AdministratorAccess` to 4 hours. A shorter time means more sign-ins but a shorter life for a stolen session. To change it, open **Permission sets → AdministratorAccess → Edit** and set the duration. Optional.
3. **Know what an unexpected alert means.** Expect an email for each session and each assignment change. Alerts you didn't expect are the ones to investigate: check who signed in, then remove the person from the group or use [break-glass](#break-glass-when-the-management-station-is-down) if a certificate or deployment is at risk.

### The management account

`IoTFleetOrgAdministrator` is a standing assignment for the small `IoTFleetOrgAdmins` group. It's needed only for Organization-level changes: running `aws/setup-org.sh` again, editing the service control policy, and new accounts. Keep that group to one or two people, keep its sessions at 1 hour, and keep fleet work out of it. It isn't assigned on the fleet account, but because Identity Center lives in the management account, its holders *could* assign themselves fleet access. They can't hide it: the assignment sends an `iot-fleet-access-identity-center` alert, the session in the fleet account sends an `iot-fleet-access-elevated-session` alert, and the organization trail records both. Every `IoTFleetOrgAdministrator` session and Organization policy change sends an alert too. The root user isn't part of any routine procedure.

### Administrator access for later changes

- **Fleet account** (Steps 2.3 to 2.7 again when an update changes a policy; Step 2.6 for a new or replaced Roles Anywhere CA, or a second management station; undoing a break-glass action): on the administrator machine, run `aws sso login --profile fleet` (add `--use-device-code` without a local browser) as a member of `IoTFleetAdmins`, and make the change. Each session sends an alert.
- **Organization** (`aws/setup-org.sh`, the service control policy): a member of `IoTFleetOrgAdmins`, with `aws sso login --profile fleet-org`. Run `aws/setup-org.sh --alert-email <address>` as usual.

Even with `AdministratorAccess`, the service control policy stops anyone but the management station from deploying or issuing device certificates. Fleet operations always go through `iotctl`.

### Break-glass, when the management station is down

Members of `IoTFleetBreakGlass` sign in to the AWS access portal and choose `IoTFleetBreakGlass`. Each session sends an alert and lasts at most 1 hour. They can:
- deactivate or revoke a device certificate (IoT Core → Security → Certificates)
- cancel a deployment (IoT Greengrass → Deployments)
- close a tunnel
- cut off the management station's AWS access: disable the Roles Anywhere trust anchor `iot-fleet-station`, or detach `IoTFleetStationProfile` from its EC2 instance

Nothing in break-glass can deploy, issue or grant anything, and the service control policy doesn't block these stop actions. Undoing a break-glass action, such as re-enabling the trust anchor, needs `AdministratorAccess` ([above](#administrator-access-for-later-changes)).

---

## What next

The management station is ready. Next:

1. **Onboard your first device** into `Base-Canary`: [ONBOARDING.md](ONBOARDING.md).
2. **Publish and deploy your first Base release** to the canary ring: [RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md#your-first-release). A device enrolled before any deployment exists simply waits, and picks up its ring's deployment as soon as there is one, so either order works.
