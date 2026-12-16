# Quick start

The steps alone, for readers who already know AWS Organizations, IAM Identity Center and Linux server administration. For explanations, the security model and the details of every script, see [FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md) (Parts 1 to 4), [SECURITY-MODEL.md](SECURITY-MODEL.md) and [ONBOARDING.md](ONBOARDING.md).

**Scope:** the AWS services and the management station. Preparing the administrator's machine, building edge devices and writing tokens to them are out of scope; devices are assumed to meet [the onboarding requirements](ONBOARDING.md#device-requirements).

**Steps are numbered Step P.N** (Part, then step), the same numbers as in FIRST-TIME-SETUP.md. The AWS scripts are named `3_…sh` to `9_…sh`; their file numbers are not step numbers, and Part 2 shows both.

| Part | Where | Steps |
|---|---|---|
| 1. AWS console setup (by hand) | AWS console | 1.1 to 1.9 |
| 2. AWS resources (scripts) | administrator machine | 2.1 to 2.8 |
| 3. Management station | management station, administrator machine | 3.1 to 3.6 |
| 4. Track administrator access | AWS console | 4.1 to 4.2 |

**Two paths.** The steps depend on where the management station runs:

- **IAM Roles Anywhere (default):** `CRED_MODE=rolesanywhere`. Step 2.6 needs the management station's CA certificate, so it runs after the first install, as Step 3.5.
- **EC2 (option):** `CRED_MODE=ec2`. Run Step 2.6 before you build the management station.

## Before you start

- **Administrator machine:** Linux with a clone of this repository, a browser, SSH access to the management station, and AWS CLI v2 with IAM Identity Center profiles `fleet` (fleet account, `AdministratorAccess`) and `fleet-org` (management account, `IoTFleetOrgAdministrator`). Setting these up is outside this guide.
- **Management station:** a fresh, dedicated Ubuntu Server 24.04 host with outbound HTTPS to AWS. Edge devices must reach it on TCP 443, 8443, 8883 and 8884 and UDP 53 and 123. Allow these only from the device networks.
- **An AWS account that will become the Organization's management account**, with its root user.

## Part 1: AWS console setup (by hand)

**Do all of Part 1 before any script.** The scripts only sign in to an existing IAM Identity Center; they create no users, groups or accounts. The sign-in for the AWS CLI profiles asks for an Identity Center *user* (not an IAM user or the root user), so the user, its group membership, the permission sets and the assignments must exist first, and you must have accepted the invitation email and registered MFA.

Everything is done in the AWS console, in the management account. Click-by-click instructions for each step: [FIRST-TIME-SETUP.md, Part 1](FIRST-TIME-SETUP.md#part-1-aws-console-setup-by-hand).

| Step | Do this | Done when |
|---|---|---|
| [1.1](FIRST-TIME-SETUP.md#step-11-secure-the-root-user) | Root user: MFA on, no access keys | root has MFA and no keys |
| [1.2](FIRST-TIME-SETUP.md#step-12-create-the-organization-and-the-fleet-account) | An AWS Organization (all features) with one new member account, the **fleet account** (for example `iot-fleet`). Root MFA on each account | both accounts are listed |
| [1.3](FIRST-TIME-SETUP.md#step-13-enable-iam-identity-center) | IAM Identity Center enabled as an **organization instance** | the dashboard shows it; note its region |
| [1.4](FIRST-TIME-SETUP.md#step-14-require-mfa-at-every-sign-in) | MFA required at every sign-in | the setting shows "every time" |
| [1.5](FIRST-TIME-SETUP.md#step-15-create-the-groups) | Groups (exact names): `IoTFleetAdmins`, `IoTFleetOperators`, `IoTFleetBreakGlass`, `IoTFleetOrgAdmins` | all four exist |
| [1.6](FIRST-TIME-SETUP.md#step-16-create-users) | Users, added to their groups (you in `IoTFleetAdmins` and `IoTFleetOrgAdmins`) | you accepted the invitation and registered MFA |
| [1.7](FIRST-TIME-SETUP.md#step-17-create-the-two-administrator-permission-sets) | Permission sets `AdministratorAccess` (4-hour sessions) and `IoTFleetOrgAdministrator` (the AdministratorAccess policy, 1-hour sessions) | both exist |
| [1.8](FIRST-TIME-SETUP.md#step-18-assign-them-to-groups-not-to-users) | `AdministratorAccess` assigned to the **group** `IoTFleetAdmins` on the **fleet account** only; `IoTFleetOrgAdministrator` assigned to `IoTFleetOrgAdmins` on the **management account**. Don't assign `AdministratorAccess` to the management account | both assignments are listed |
| [1.9](FIRST-TIME-SETUP.md#step-19-check-it) | Open the AWS access portal URL and sign in | the portal lists both accounts. Keep the access portal URL and the Identity Center region at hand |

## Part 2: AWS resources (administrator machine)

Run these on the **administrator machine**, from your clone of `iot-fleet`, signed in with `aws sso login --profile fleet` and `--profile fleet-org` (add `--use-device-code` if there's no local browser). Never run them on the management station; the scripts refuse to.

```bash
export AWS_REGION=us-east-1                    #           optional; this is the default
aws/3_create_folder-n-environment.sh             # Step 2.1  writes aws/env.sh; refuses the management account
aws/setup-org.sh --alert-email <address>         # Step 2.2  management account: permission sets, SCP, org trail, alerts
aws/5_create-token-exchange-role-n-alias.sh      # Step 2.3  device role and role alias
aws/6_create_iot-core-device-policy.sh           # Step 2.4  IoTFleetCoreDevicePolicy
aws/7_create_iot-deployment-groups.sh            # Step 2.5  Base-Canary/Prod
aws/9_create_access-controls.sh --alert-email <address>   # Step 2.7  fleet account: session and root alerts
```

Don't `export AWS_PROFILE=fleet-org`; `aws/setup-org.sh` passes the profile itself. Confirm the subscription emails that Steps 2.2 and 2.7 trigger, one per region and account. Neither needs the management station, so run them now and the alerts are working while you build the station. From Step 2.2 on, the service control policy `IoTFleetGuardrails` lets only `IoTFleetStationRole` deploy, issue device certificates or open tunnels in the fleet account.

### Step 2.6: The station's AWS role (EC2 option only; Roles Anywhere runs it as Step 3.5)

```bash
aws/8_create_station-role.sh ec2
```

Then attach the instance profile `IoTFleetStationProfile` to the management station's instance, with IMDSv2 required.

**On-premises VM:** skip Step 2.6 for now. It runs as Step 3.5.

### Step 2.8: Check the result (optional)

```bash
aws/lib/policy.sh render                         # every policy, offline, into aws/build/policies/
```

When the SSO session expires (`Token has expired`), run `aws sso login --profile fleet` (or `fleet-org`). Steps 2.1 to 2.7 are safe to re-run.

## Part 3: Management station

### Step 3.1: Set up SSH access (administrator machine)

```bash
ssh-keygen -t ed25519                          # if you don't already have a key
ssh-copy-id <you>@<management-station>
ssh <you>@<management-station>
```

### Step 3.2: Get the code (management station)

```bash
git clone https://github.com/joecupano/iot-fleet iot-fleet && cd iot-fleet
```

Don't install compilers or `-dev` packages on the management station, and don't run anything in `aws/` there. `install.sh` installs AWS CLI v2, and `localproxy` and `aws_signing_helper` from `mgt-station/bin/`.

### Step 3.3: Create `station.env` (management station)

```bash
cp mgt-station/station.env.example station.env
```

Edit it and replace every placeholder:

| Setting | Value |
|---|---|
| `AWS_REGION`, `ACCOUNT_ID`, `TES_ROLE`, `TES_ALIAS`, `DEVICE_POLICY` | copy these values from `aws/env.sh` on the administrator machine (not the whole file) |
| `STATION_HOST` | the management station's own name (or IP); devices do not use it |
| `STATION_EDGE_IP` | the management station's own IP address on the edge device network; devices reach the station only by this IP |
| `EDGE_NETWORKS` | the edge device networks as comma-separated CIDRs; never `0.0.0.0/0` |
| `STATION_ENROLL_PORT` | `8884` |
| `CRED_MODE` | `rolesanywhere` (default) or `ec2` |
| `RA_*` | leave these out for now |
| `SUDO_NOPASSWD` | `0` (the default) or `1` |

### Step 3.4: Install (management station)

```bash
sudo mgt-station/install.sh --env station.env
```

- **Roles Anywhere (default):** the run ends with a warning that AWS access isn't configured yet. That is expected. Go to Step 3.5.
- **EC2 option:** the install is complete. Go to Step 3.6.

### Step 3.5: Roles Anywhere handoff (default; skip on EC2)

This is Step 2.6 for an on-premises station. On the **administrator machine**, in the cloned `iot-fleet` directory:

```bash
scp <you>@<management-station>:/etc/iot-fleet/rolesanywhere-ca.pem ca.pem
aws/8_create_station-role.sh rolesanywhere ca.pem   # prints RA_TRUST_ANCHOR_ARN, RA_PROFILE_ARN, RA_ROLE_ARN
```

On the **management station**, add the three `RA_*` lines to `station.env` and run the installer again:

```bash
sudo mgt-station/install.sh --env station.env      # should finish without the warning
```

### Step 3.6: Add administrators and check AWS access (management station)

```bash
sudo usermod -aG iot-management <admin>        # once for each administrator
# that administrator logs out and back in, then runs:
iotctl endpoints                               # first AWS call; confirms the station's credentials work
```

## Part 4: Track administrator access

Once `iotctl endpoints` works ([FIRST-TIME-SETUP.md, Part 4](FIRST-TIME-SETUP.md#part-4-track-administrator-access)):

1. **Step 4.1, test the alert:** sign in to the access portal, open `AdministratorAccess` on the fleet account, and check that an `iot-fleet-access-elevated-session` alert email arrives.
2. **Step 4.2, review:** check the members of `IoTFleetAdmins` and `IoTFleetOrgAdmins`, and optionally shorten the `AdministratorAccess` session.

Administrator access to the fleet account is a standing assignment, tracked by alerts, with no approval step. Organization-level changes (`aws/setup-org.sh`, the SCP) use `IoTFleetOrgAdministrator`. Every session alerts.

## Done

The management station is ready. Next:

1. Onboard your first device: [ONBOARDING.md](ONBOARDING.md).
2. Publish and deploy your first release: [RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md#your-first-release).

If a step fails, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).
