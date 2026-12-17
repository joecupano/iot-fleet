# Administrator workstation setup

This guide sets up the administrator workstation and the tools that build images for the edge devices. It is the workstation half of the fleet: the AWS account and the management station are set up separately (the `management-station` branch), and are only prerequisites here.

## Prerequisites

- **Workstation:** Ubuntu 24.04 (WSL2 works), a browser, and 20 GB of free disk space for image builds. Your own laptop, desktop or VM.
- **From the AWS setup:** the fleet account's IAM Identity Center sign-in URL and an `AdministratorAccess` assignment on the fleet account.
- **From the management station:** a login on it (SSH), so that the bundle step can copy its public identity.

## Step 1: Install the base tools

```bash
sudo apt install -y git curl unzip openssl python3 openssh-client
```

## Step 2: Get the repository and run the tests

```bash
git clone https://github.com/joecupano/iot-fleet && cd iot-fleet
tests/run.sh                                   # offline checks; must pass
```

Run every later command from this `iot-fleet` directory. Use a clone at the same commit the management station runs.

## Step 3: Install the image-building tools

All image work happens on the workstation; the management station takes no part.

```bash
sudo apt install -y xz-utils qemu-utils qemu-user-static binfmt-support cloud-guest-utils e2fsprogs \
  gpg ubuntu-keyring ubuntu-cloudimage-keyring  # workstation/image/build-image.sh (qemu-user-static: arm64 images on x86_64)
sudo snap install rpi-imager                   # writes each Pi's card; on WSL2, use Raspberry Pi Imager on Windows
sudo apt install -y binutils                   # workstation/components/build-artifact.sh (component artifacts)
```

You also need an SD-card reader for Pis, a USB SSD enclosure or an Ubuntu live USB for NUCs, and a USB stick for tokens.

## Step 4: Install the AWS CLI and sign in

```bash
workstation/1_install_aws-cli.sh               # AWS CLI v2
workstation/2_configure_credentials.sh         # SSO sign-in; choose the fleet account and AdministratorAccess
```

The session lasts several hours. When commands fail with "Token has expired", run `aws sso login --profile fleet`.

## Step 5: Set up SSH access to the management station

Give your workstation a key and have a management station administrator install it for your account (your login on the station is in the `iot-management` group). Check:

```bash
ssh <you>@<management-station> true
```

## Step 6: Pin the base images and Greengrass (once per version)

The repository already pins the releases below. Skip to Step 7 unless you want newer ones.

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

## Step 7: Create the bundles

```bash
workstation/image.sh bundle --platform rpi --station <you>@<management-station>   # writes edge-image-bundle-rpi.tar
workstation/image.sh bundle --platform nuc --station <you>@<management-station>   # writes edge-image-bundle-nuc.tar
```

A bundle holds `edge/host-prep.sh`, the pinned Greengrass files and the station's public identity (CA certificate, SSH public key, `station.conf`). Nothing in it is secret. It is refused if this clone's `edge/host-prep.sh` differs from the station's.

## Step 8: Build the images

```bash
sudo workstation/image/build-image.sh --platform rpi --bundle edge-image-bundle-rpi.tar
sudo workstation/image/build-image.sh --platform nuc --bundle edge-image-bundle-nuc.tar
```

The images are written to `build/image/edge-<platform>-<date>-<baseline>.img.xz`, each with a manifest and its package state (`.dpkg-status`).

## Step 9: Record the package states and build the first change set

Packages reach running devices only this way:

```bash
workstation/hostupdate.sh states add arm64 build/image/edge-rpi-<date>-<baseline>.dpkg-status
workstation/hostupdate.sh states add amd64 build/image/edge-nuc-<date>-<baseline>.dpkg-status
workstation/image.sh hostupdate-artifact
workstation/hostupdate.sh build --snapshot 20261208T000000Z       # updates since the images were built
git add mgt-station/services/base/components/com.ne2z.platform.HostUpdate && git commit -m "HostUpdate artifacts"
```

Then have the management station's clone updated and `install.sh` re-run ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#update-the-management-stations-code)).

## Done

You have a Pi and a NUC image. Next: write each image to its device, write its enrollment token and enroll it ([DEVICE-SETUP.md](DEVICE-SETUP.md#prepare-and-enroll-each-device)). To set up a second workstation, see [ADD-WORKSTATION.md](ADD-WORKSTATION.md). Problems: [TROUBLESHOOTING.md](TROUBLESHOOTING.md).
