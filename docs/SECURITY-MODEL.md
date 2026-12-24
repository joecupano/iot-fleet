# Security model

This is the reasoning behind the setup in [FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md): which keys and roles exist, who proves what to whom, and what each permission allows. You don't need to read it to run the steps, but the steps use its terms. The PKI details are in [CREDENTIAL.md](CREDENTIAL.md).

## Key ideas

You don't need to know PKI (public-key infrastructure) or AWS well to run this project, but these terms come up throughout.

**Keys and certificates (PKI):**

- **Key pair:** a *private key*, which is secret and stays on the machine that created it, plus a matching *public key*, which can be shared freely. A machine proves who it is by using its private key; anyone with the public key can check the proof. Nobody can work out the private key from the public key.
- **Certificate:** a public file that says "this public key belongs to this name", signed by a certificate authority. Certificates are not secret; the private key that goes with one is.
- **Certificate authority (CA):** a key pair whose only job is signing certificates. Trusting a CA means accepting every certificate it has signed. The CA's own certificate is public; its private key must be guarded, because whoever holds it can issue certificates.
- **Certificate signing request (CSR):** a request that carries a new public key to a CA, asking for a certificate. The private key is never part of it, so a machine can get a certificate without its private key ever leaving.
- **Trust anchor:** the CA certificate a party is configured to trust. A device, for example, ships with two built into its image.

**AWS:**

- **IAM role:** a named set of permissions with no password and no long-term key. A trusted person or machine *assumes* the role and receives temporary credentials that expire after minutes or hours. This project never uses *access keys*, the long-lived alternative that can leak and keep working.
- **Policy:** a JSON document listing what is allowed, on which resources. In this project, IAM policies attach to roles, IoT policies attach to device certificates, and bucket policies attach to S3 buckets. Everything not allowed is denied.
- **IAM user and `aws login`:** the lab's one person signs in to the console as an IAM user with MFA. `aws login` turns that console sign-in into short-lived CLI credentials, refreshed for up to 12 hours, with no access keys (Steps 2.1 and 2.4).
- **IoT thing, thing group:** AWS IoT's record for one device, and a named group of them. The fleet uses groups as deployment rings: a canary and a production ring for each service (Step 2.8).
- **Role alias:** a name that lets a device exchange its certificate for temporary credentials for an IAM role (Step 2.6).

## Who proves what, and how

Every connection in the fleet starts with one side proving its identity to the other. The table shows each one and where its pieces come from.

| Who | Proves itself to | With | Gets permission from | Created in |
|---|---|---|---|---|
| **You**, the lab's administrator | AWS console and CLI (the lab account) | your IAM user's password and MFA; `aws login` for the CLI (short-lived, refreshed for up to 12 hours; no access keys) | `AdministratorAccess`, attached to the IAM user | Step 2.1 |
| Management station (Roles Anywhere, default) | AWS | its own certificate, signed by its own Roles Anywhere CA; AWS trusts that CA as a trust anchor | `IoTFleetStationRole` | the CA in Step 3.4; the trust anchor, role and profile in Step 3.5, by `workstation/4_create_aws-resources.sh` |
| Management station (EC2, option) | AWS | the EC2 instance profile: AWS hands the instance temporary credentials through its metadata service (IMDSv2) | `IoTFleetStationRole` | Step 3.5, by `workstation/4_create_aws-resources.sh --station ec2` |
| Management station | Devices, during enrollment | its MQTT server certificate, signed by the *station CA*. Devices trust that CA because it is built into the image | — | Step 3.4; the image in [DEVICE-SETUP.md](DEVICE-SETUP.md) |
| Management station | Devices, for SSH | the `iot-fleet` SSH key, whose public half is built into the image | — | Step 3.4; the image in [DEVICE-SETUP.md](DEVICE-SETUP.md) |
| Device | management station, during enrollment | its one-time enrollment token | — | [DEVICE-SETUP.md](DEVICE-SETUP.md) |
| Device | AWS | its device certificate, issued by AWS IoT from the device's CSR when an administrator approves it | the IoT policy `IoTFleetCoreDevicePolicy`, and `GreengrassV2TokenExchangeRole` through the role alias (1-hour credentials) | Steps 2.5 to 2.7; the certificate in [DEVICE-SETUP.md](DEVICE-SETUP.md) |
| AWS | Device | AWS's own server certificates. The device trusts Amazon Root CA 1, built into the image | — | the image |

The station CA and the Roles Anywhere CA are two separate CAs, both on the management station. The station CA only vouches for the management station to the devices. The Roles Anywhere CA only vouches for the management station to AWS. Neither CA signs device certificates; AWS IoT does that.

## What each identity holds

| Identity | Where | Holds | Used for |
|---|---|---|---|
| Person (for example `alice`) | management station, own account | nothing secret | `iotctl` through `sudo -u iot-fleet`; every command is logged with the name |
| `iot-fleet` (management station service account) | `/var/lib/iot-fleet` (0700) | device SSH key, broker login, Roles Anywhere client key (if used), enrollment state | all AWS calls (short-lived role credentials) and all device sessions |
| root (management station) | `/etc/iot-fleet/private` (0700) | the station CA key and the Roles Anywhere CA key | signing the management station's own certificates, daily if due ([certificate renewal](DEVICE-MANAGEMENT.md#certificates-on-the-management-station)) |
| `IoTFleetStationRole` | AWS IAM | — | least-privilege fleet operations (`workstation/build/policies/station.json`) |
| Device certificate | device `/etc/greengrass/device.key` | private key generated on the device | AWS IoT Core, Greengrass, the device role (own S3 prefix) |
| `iot-admin` (Pi) | Device | the management station's public key only | SSH from localhost (secure tunnel) while sshd is on, `sudo`. sshd is off unless an `ssh-enable` job opened a window of at most 120 minutes |
| Enrollment token | Pi boot partition, NUC EFI partition or `IOT-TOKEN` stick, then the device's private state | one-time secret; the management station keeps only hashes | the first MQTT/TLS login to the management station |

## Security notes

**Credentials**

- **No long-lived AWS keys anywhere.** You sign in as an IAM user with MFA, and `aws login` gives the CLI short-lived credentials. The management station uses IAM Roles Anywhere (default) or an EC2 instance profile, and devices use 1-hour credentials from their certificates. `iotctl` refuses to run if any static key is configured, and no workstation script creates an access key.
- **Setup and operations stay apart, even with one person.** Your `AdministratorAccess` session on the workstation creates the AWS resources (Part 2 and Step 3.5). Day-to-day lifecycle work (enrolling, deploying, jobs, rotation, tunnels, retirement) goes through `iotctl` on the management station, under the least-privilege `IoTFleetStationRole`. The setup scripts refuse to run on the management station, and the station never holds your credentials.
- **What devices may do in AWS is set by the device role, its role alias and the device IoT policy**, all rendered from this repository and checked by `tests/run.sh` before the scripts apply them.

**Least privilege: what each step allows.** Each permission is as narrow as the job needs. You can read every policy offline with `workstation/lib/policy.sh render`; the scripts apply exactly those files.

| Resource | Allows only | Created in |
|---|---|---|
| S3 artifact bucket | no public access, encryption at rest, versioning, HTTPS-only requests; devices cannot write to it | Step 2.5 |
| `GreengrassV2TokenExchangeRole` (devices' AWS role) | read fleet component artifacts; write its own Greengrass log streams (no S3 writes) | Step 2.5 |
| `IoTFleetCoreDevicePolicy` (IoT policy on each device certificate) | connect, publish and subscribe only as the thing the certificate belongs to; receive only its own tunnel notifications; use only the fleet role alias | Step 2.7 |
| `IoTFleetStationRole` (management station's AWS role) | fleet operations, with no IAM access, no policy authoring, and SSH tunnels to `edge-*` things only | Step 3.5 |

**Device identity and enrollment**

- **Each device's private key is made on the device and never leaves it.** It is an EC P-256 key, generated on first boot. The management station sees only the device's CSR and the finished, public certificate.
- **Enrollment needs two things:** a one-time, expiring token per device (the management station keeps only hashes), and a person approving the request in the management station's queue. A serial number or claimed ring alone authorizes nothing.
- **The image holds no per-device identity.** It contains no device keys, no certificates and no tokens, only public trust anchors and the management station's public SSH key, so a copied image is not a copied device.
- **Trust anchors on the device:** the station CA, for enrollment, and Amazon Root CA 1, for AWS, end to end. Both come from the image.

**Network**

- **The management station is each device's only peer.** The device drops all inbound traffic and sends traffic only to the management station, by IP, on TCP 443/8443/8883/8884 and UDP 53/123, from its first boot ([DEVICE-SETUP.md](DEVICE-SETUP.md#network-at-first-boot)).
- **Devices never start an update or fetch a package.** They have no package sources, and Ubuntu's update timers are masked. Every package change is a change set built on the workstation and pushed in the HostUpdate component through Greengrass ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#package-change-sets)).
- **The management station's DNS answers only AWS names.** Its TLS pass-through accepts only the device networks and the allow-listed AWS hostnames, with S3 limited to the fleet's two buckets and the AWS-owned Greengrass artifact buckets you list in `DEVICE_EXTRA_BUCKETS`. Every name a device asks for is logged in `/var/log/nginx/iot-fleet-stream.log`; refused ones show the upstream `invalid.invalid`.
- **The pass-through never decrypts.** It forwards the encrypted connection unchanged, so the management station can route AWS traffic and log the hostnames, but cannot read or forge it.

**Accounts**

- **On the device,** `iot-admin` is the only login account: key-only, the management station's key only, and from localhost only, which means only through a secure tunnel. The baseline locks every other login-capable account and reports a new one as drift.
- **On the management station,** people log in with their own accounts, and membership of the `iot-management` group lets them run `iotctl`. Every operational secret belongs to the `iot-fleet` service account (`/var/lib/iot-fleet`, mode 0700). The two CA keys, which can create new identities, are root-only (`/etc/iot-fleet/private`).

**Software on the device**

- **Service components never run as root.** They run as `ggc_user` and change nothing on the host. The host baseline (`edge/host-prep.sh`, applied by the image and afterwards by the Base platform component `com.ne2z.platform.HostUpdate`) owns every package, udev rule and permission. `iotctl release` refuses a root recipe in any service but Base.
- **Every change to a running device arrives through AWS.** Components and host updates through Greengrass deployments; reboots, checks and certificate rotation through AWS IoT Jobs that only the management station can create, and that the device's agent accepts only from a fixed list of actions. The secure tunnel is for interactive shells only.
- **Components bring their own programs.** A service's binaries and libraries ship inside its component, built from pinned, signature-checked Ubuntu packages and checked file by file on the device before use. The baseline installs no service software, so adding a service never changes the host.
- **Hardware access is by group, not root:** `plugdev` (USB), `dialout` (USB serial), `bluetooth` (BlueZ over D-Bus), and one sudo rule for a read-only WiFi scan. WiFi is never associated and Bluetooth networking (`bnep`) is blocked, so neither radio can become a network path.

## What the lab leaves out

The lab keeps every protection on the devices and the management station: device keys made on the device, two-factor enrollment, the station as the devices' only peer, the device firewall, the bounded SSH window, pinned releases and staged rings. What it leaves out is the AWS account structure that protects a fleet run by several people. A production fleet would add:

| Left out | What it does in a production fleet | In the lab |
|---|---|---|
| a separate fleet member account in an AWS Organization | lets a service control policy guard the fleet, and keeps fleet administrators out of the Organization | one standalone account |
| the service control policy `IoTFleetGuardrails` | denies deploying, issuing device certificates, creating jobs and opening tunnels to everyone but `IoTFleetStationRole`, administrators included | your `AdministratorAccess` session *could* deploy to or enroll devices directly. Don't: go through `iotctl`, so the lifecycle you test is the real one |
| IAM Identity Center, groups and permission sets (operators, break-glass, IoT administrator) | separate duties for separate people | one IAM user with `AdministratorAccess` |
| the organization trail and access alerts | alert on every administrator or root session, and every Organization or Identity Center change | CloudTrail's default 90-day event history in the account. Nothing alerts |
| a qualified cryptographic baseline (for example FIPS 140-3 validated modules) | evidence that each release uses approved cryptography | the stock Ubuntu 24.04 and AWS SDK crypto |

**Break-glass in the lab** is your own session. If the management station is down and something must stop: set a device certificate INACTIVE or REVOKED (**IoT Core → Security → Certificates**), cancel a deployment (**IoT Greengrass → Deployments**), close a tunnel, or cut off the station by disabling the Roles Anywhere trust anchor `iot-fleet-station` (or detaching its EC2 instance profile).

Don't use the lab account for a production fleet. Production needs its own account structure, people and guardrails, built on the same device and station design.
