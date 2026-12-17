# Add an administrator workstation

Use this document to set up a new administrator workstation for a deployment that already exists: to replace a workstation, to give a second administrator their own, or to add a second machine for yourself. Nothing is reset, deleted or re-created. The AWS resources, the management station and the enrolled devices stay as they are.

To wipe a lab and start again instead, use [LAB-SETUP.md](LAB-SETUP.md).

## What is shared and what is yours

A workstation holds no secrets that another needs, so there is nothing to copy from an old one. Do not copy `~/.aws` or `workstation/env.sh` between machines: sign in again and let Step 2.7 write a new `env.sh`.

| Item | Shared by every workstation | Per administrator or machine |
|---|---|---|
| AWS resources (buckets, roles, IoT policy, rings, alerts, guardrails) | yes, they exist once | |
| Management station and enrolled devices | yes | |
| The pins (`workstation/image/*.lock`), the code | yes, in the Git repository | |
| AWS sign-in | | your own IAM Identity Center user, with MFA |
| SSH access to the management station | | your own SSH key, and your own account on the station |
| `workstation/env.sh`, `~/.aws/config` | | written on each workstation |

Devices don't care which workstation built their image: they trust the management station's CA and SSH key, which the image carries.

## Before you start

You need:

- the management station's address, and an account on it that you can already log in to, or an administrator who can create one for you
- your IAM Identity Center user. A workstation belongs to the **IoT administrator** duty: for a new IoT administrator, an account administrator creates the user first ([Step 2.6](FIRST-TIME-SETUP.md#step-26-create-users)) and adds it to `IoTFleetIoTAdmins` ([Step 2.5](FIRST-TIME-SETUP.md#step-25-create-the-groups)), which holds `IoTFleetIoTAdministrator` on the fleet account ([Step 2.10](FIRST-TIME-SETUP.md#step-210-assign-them-to-groups-not-to-users)). Account administrators (`IoTFleetAdmins`, `IoTFleetOrgAdmins`) work in the browser console and need no workstation for it. Check that the person's access portal lists the fleet account ([Step 2.11](FIRST-TIME-SETUP.md#step-211-check-the-sign-in)).
- the AWS region the fleet uses (`AWS_REGION` in the existing `workstation/env.sh`, `us-east-1` unless you chose another)

## Steps

### 1. Build the workstation

Follow [Part 1](FIRST-TIME-SETUP.md#part-1-the-administrator-workstation): Step 1.1 for the base tools and the VM size (60 GB disk), Step 1.2 to clone `https://github.com/joecupano/iot-fleet` and run the tests, and Step 1.3 for the image-building tools if this workstation will build images.

### 2. Sign in to AWS and write `env.sh`

From the clone:

1. [Step 3.1](FIRST-TIME-SETUP.md#step-31-install-the-aws-cli): install the AWS CLI.
2. [Step 3.2](FIRST-TIME-SETUP.md#step-32-sign-in-from-the-workstation): sign in. Run `workstation/3_configure_credentials.sh` for the `fleet` profile (the fleet account, `IoTFleetIoTAdministrator`). There is no second profile. On a VM without a local browser, add `--use-device-code`. Enter the same region as the fleet's, not a blank.
3. [Step 2.7](FIRST-TIME-SETUP.md#step-27-render-the-policies): run `workstation/2_create_folder-n-environment.sh --account <fleet account id> --region <region>`. It only writes `workstation/env.sh` and renders the policies, with no AWS calls, so the resource names match the existing resources.

Do **not** re-run Steps 3.4 to 3.6 or any console step. Those create the resources, which already exist.

### 3. Get SSH access to the management station

```bash
ssh-keygen -t ed25519                          # if you have no key on this machine
ssh-copy-id <you>@<management-station>         # asks for your password on the station once
ssh <you>@<management-station>                 # should log in without a password
```

A **new administrator** also needs their own account on the station. An existing administrator, with `sudo` on the station, runs:

```bash
sudo adduser alice
sudo usermod -aG iot-management alice          # alice logs out and back in before this applies
```

([DEVICE-MANAGEMENT.md, Administrators](DEVICE-MANAGEMENT.md#administrators) covers adding and removing them.) If you are only adding a machine for yourself, you already have an account and nothing else changes.

### 4. Check that it works

```bash
aws sts get-caller-identity --profile fleet --query Account --output text          # the fleet account ID
source workstation/env.sh && echo "$AWS_REGION $ACCOUNT_ID"                         # region and the same fleet account ID
workstation/4_verify_console-setup.sh                                               # read-only check of the console setup
ssh <you>@<management-station> iotctl endpoints                                     # the station's AWS access works
```

All five should succeed. The two account IDs must differ, and the `fleet` one must match `ACCOUNT_ID`.

### 5. Use the same code as the station

`bundle` refuses to build when this workstation's `host-prep.sh` differs from the management station's. Check that both machines are on the same commit:

```bash
git log -1 --format=%h                                          # here
ssh <you>@<management-station> 'git -C ~/iot-fleet log -1 --format=%h'
```

If they differ, update the older one (`git pull`). If the repository's history was ever rewritten, use `git fetch origin && git reset --hard origin/main` on a clone that has no local work.

You can now build images ([DEVICE-SETUP.md](DEVICE-SETUP.md)) or run any other workstation task.

## When you retire the old workstation

- **Remove its SSH key** from `~/.ssh/authorized_keys` on the management station, in the account that used it.
- **If a person leaves,** also remove them from `IoTFleetIoTAdmins` (and the other groups) in IAM Identity Center, and run `sudo gpasswd -d alice iot-management` on the station. Group changes send an alert email.
- **Delete the old VM's disk.** It holds cached sign-in tokens in `~/.aws`, and old image files that carry the management station's public identity. Short-lived sessions expire on their own, but there is no reason to keep them.

## If something fails

| Symptom | Check |
|---|---|
| The browser sign-in shows a connection error for `127.0.0.1` | The browser isn't on the machine running the CLI. Add `--use-device-code` to the command in Step 3.2 |
| The access portal doesn't list the fleet account | The user isn't in `IoTFleetIoTAdmins`, or the group isn't assigned `IoTFleetIoTAdministrator` on the fleet account ([Step 2.10](FIRST-TIME-SETUP.md#step-210-assign-them-to-groups-not-to-users)) |
| `workstation/4_verify_console-setup.sh` stops: the profile is signed in to a different account | Delete the `[profile fleet]` section from `~/.aws/config` and run Step 3.2 again, choosing the fleet account and `IoTFleetIoTAdministrator` |
| `Invalid endpoint: https://iot..amazonaws.com` | The profile has no default region. Run `aws configure set region <region> --profile fleet` |
| Commands stop at a `:` prompt | That is the AWS CLI pager. Press `q`, then run `aws configure set cli_pager "" --profile fleet` |
| `bundle` asks for a password or repeats the key passphrase | Your key isn't installed on the station: run `ssh-copy-id` again, or `ssh-add` first |
| Your own AWS call fails with an explicit deny from a service control policy | Expected for deployments, device certificates and tunnels: only the management station may do those ([FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md#part-5-track-administrator-access)) |
