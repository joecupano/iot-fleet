# Replace the administrator workstation

Use this document to set up a new workstation for a lab that already exists: to replace the old one, or to add a second machine for yourself. Nothing is reset, deleted or re-created. The AWS resources, the management station and the enrolled devices stay as they are.

To wipe the lab and start again instead, use [LAB-SETUP.md](LAB-SETUP.md).

## What carries over

A workstation holds no secrets the lab needs, so there is nothing to copy from the old one. Don't copy `~/.aws` or `workstation/env.sh` between machines: sign in again and let Step 2.3 write a new `env.sh`.

| Item | Where it lives |
|---|---|
| AWS resources (roles, bucket, IoT policy, role alias, rings) | the lab account: they exist once |
| Management station and enrolled devices | unchanged |
| The pins (`workstation/image/*.lock`), the code | the Git repository |
| AWS sign-in | your IAM user (Step 2.1), signed in again with `aws login` on the new machine |
| SSH access to the management station | your SSH key on the new machine, added to your account on the station |
| `workstation/env.sh`, `~/.aws/config` | written again on the new machine |

Devices don't care which workstation built their image: they trust the management station's CA and SSH key, which the image carries.

You need the management station's address, the lab account ID, and the region (`us-east-1` unless you chose another).

## Steps

### 1. Build the workstation

Follow [Part 1](FIRST-TIME-SETUP.md#part-1-the-administrator-workstation): Step 1.1 for the base tools and the VM size (60 GB disk), Step 1.2 to clone `https://github.com/joecupano/iot-fleet`, switch to the `simple` branch (`git checkout simple`) and run the tests, and Step 1.3 for the image-building tools.

### 2. Write `env.sh` and sign in

From the clone:

1. [Step 2.2](FIRST-TIME-SETUP.md#step-22-install-the-aws-cli): `workstation/1_install_aws-cli.sh`.
2. [Step 2.3](FIRST-TIME-SETUP.md#step-23-write-envsh-and-render-the-policies): `workstation/2_create_folder-n-environment.sh --account <lab account id> --region <region>`. It makes no AWS call, so the resource names match the existing resources.
3. [Step 2.4](FIRST-TIME-SETUP.md#step-24-sign-in-from-the-workstation): `workstation/3_configure_credentials.sh` (add `--remote` on a VM without a local browser).

Steps 2.5 to 2.8 are safe to re-run but not needed: the resources exist.

### 3. Get SSH access to the management station

```bash
ssh-keygen -t ed25519                          # if you have no key on this machine
ssh-copy-id <you>@<management-station>         # asks for your password on the station once
ssh <you>@<management-station>                 # should log in without a password
```

### 4. Check that it works

```bash
aws sts get-caller-identity --profile fleet --query Account --output text   # the lab account ID
source workstation/env.sh && echo "$AWS_REGION $ACCOUNT_ID"                  # region and the same account ID
workstation/teardown-aws.sh --devices-only                                   # read-only: lists the enrolled devices' AWS records
ssh <you>@<management-station> iotctl endpoints                              # the station's AWS access works
```

All should succeed, and the account IDs must match. The teardown command only reads without `--apply`.

### 5. Use the same code as the station

`bundle` refuses to build when this workstation's `host-prep.sh` differs from the management station's. Check that both machines are on the same commit:

```bash
git log -1 --format=%h                                          # here
ssh <you>@<management-station> 'git -C ~/iot-fleet log -1 --format=%h'
```

If they differ, update the older one (`git pull`).

You can now build images ([DEVICE-SETUP.md](DEVICE-SETUP.md)) or run any other workstation task.

## When you retire the old workstation

- **Remove its SSH key** from `~/.ssh/authorized_keys` in your account on the management station.
- **Sign it out:** `aws logout --profile fleet` on the old machine, if it still runs.
- **Delete the old VM's disk.** It holds the cached sign-in in `~/.aws/login/cache`, and old image files that carry the management station's public identity.

## If something fails

| Symptom | Check |
|---|---|
| `too old for 'aws login'` | Run `workstation/1_install_aws-cli.sh` again: it updates the CLI |
| The browser sign-in never returns to the terminal | The browser isn't on the machine running the CLI. Run `workstation/3_configure_credentials.sh --remote` and paste the code |
| A script stops: the profile is signed in to a different account | `aws logout --profile fleet`, then run Step 2.4 again and sign in as the lab's IAM user |
| `Invalid endpoint: https://iot..amazonaws.com` | The profile has no default region. Run `aws configure set region <region> --profile fleet` |
| Commands stop at a `:` prompt | That is the AWS CLI pager. Press `q`, then run `aws configure set cli_pager "" --profile fleet` |
| `bundle` asks for a password or repeats the key passphrase | Your key isn't installed on the station: run `ssh-copy-id` again, or `ssh-add` first |
