# Add an administrator workstation

Use this document to set up a new administrator workstation for a deployment that already exists: to replace a workstation, to give a second administrator their own, or to add a second machine for yourself. Nothing is reset, deleted or re-created. The AWS resources, the management station and the enrolled devices stay as they are. To set up the first workstation, use [WORKSTATION-SETUP.md](WORKSTATION-SETUP.md).

## What is shared and what is yours

A workstation holds no secrets that another needs, so there is nothing to copy from an old one. Do not copy `~/.aws` between machines: sign in again.

| Item | Shared by every workstation | Per administrator or machine |
|---|---|---|
| AWS resources, management station and enrolled devices | yes, they exist once | |
| The pins (`workstation/image/*.lock`), the code | yes, in the Git repository | |
| AWS sign-in | | your own IAM Identity Center user, with MFA |
| SSH access to the management station | | your own SSH key, and your own account on the station |
| `~/.aws/config` | | written on each workstation |

Devices don't care which workstation built their image: they trust the management station's CA and SSH key, which the image carries.

## Before you start

You need:

- the management station's address, and an account on it that you can already log in to, or an administrator who can create one for you
- your IAM Identity Center user, in `IoTFleetAdmins`, with `AdministratorAccess` on the fleet account (a new administrator's user is created by an existing administrator; see the management-station documentation)
- the AWS region the fleet uses (`us-east-1` unless the fleet chose another)

## Steps

### 1. Build the workstation

Follow steps 1 to 3 of [WORKSTATION-SETUP.md](WORKSTATION-SETUP.md) (base tools, clone and tests, image-building tools; 60 GB of disk).

### 2. Sign in to AWS

```bash
workstation/1_install_aws-cli.sh
workstation/2_configure_credentials.sh         # the fleet profile; on a VM without a local browser add --use-device-code
```

Enter the same region as the fleet's, not a blank. Do **not** re-create any AWS resources: they already exist.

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

([DEVICE-MANAGEMENT.md, Administrators](DEVICE-MANAGEMENT.md#administrators) covers adding and removing them.)

### 4. Check that it works

```bash
aws sts get-caller-identity --profile fleet --query Account --output text          # the fleet account ID
ssh <you>@<management-station> iotctl endpoints                                     # the station's AWS access works
```

### 5. Use the same code as the station

`bundle` refuses to build when this workstation's `host-prep.sh` differs from the management station's. Check that both machines are on the same commit:

```bash
git log -1 --format=%h                                          # here
ssh <you>@<management-station> 'git -C ~/iot-fleet log -1 --format=%h'
```

If they differ, update the older one (`git pull`).

You can now build images ([DEVICE-SETUP.md](DEVICE-SETUP.md)) or run any other workstation task.

## When you retire the old workstation

- **Remove its SSH key** from `~/.ssh/authorized_keys` on the management station, in the account that used it.
- **If a person leaves,** also remove them from `IoTFleetAdmins` in IAM Identity Center, and run `sudo gpasswd -d alice iot-management` on the station.
- **Delete the old VM's disk.** It holds cached sign-in tokens in `~/.aws`, and old image files that carry the management station's public identity.

## If something fails

| Symptom | Check |
|---|---|
| The browser sign-in shows a connection error for `127.0.0.1` | The browser isn't on the machine running the CLI. Add `--use-device-code` to the sign-in command |
| The access portal doesn't list the fleet account | The user isn't in `IoTFleetAdmins`, or the group isn't assigned `AdministratorAccess` on the fleet account |
| `Invalid endpoint: https://iot..amazonaws.com` | The profile has no default region. Run `aws configure set region <region> --profile fleet` |
| Commands stop at a `:` prompt | That is the AWS CLI pager. Press `q`, then run `aws configure set cli_pager "" --profile fleet` |
| `bundle` asks for a password or repeats the key passphrase | Your key isn't installed on the station: run `ssh-copy-id` again, or `ssh-add` first |
