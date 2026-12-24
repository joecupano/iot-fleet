# IoT Fleet: simple lab

A fleet of edge devices managed with **AWS IoT Greengrass nucleus lite**.

**This is the `simple` branch:** a lab for testing the lifecycle management of the devices and their workloads, run by **one person in one AWS account**. Scripts create every AWS resource, and a teardown script resets the lab. The devices, the management station and `iotctl` work exactly as on `main`. Only the multi-person, multi-account AWS setup is gone (AWS Organization, IAM Identity Center, service control policy, alerts); [docs/SECURITY-MODEL.md](docs/SECURITY-MODEL.md#what-the-simple-lab-leaves-out) lists what that gives up.

- **Application-neutral:** this branch covers only the secure onboarding and lifecycle management of the edge devices: enrollment, identity and certificates, release rings, host updates, remote actions, shell access and retirement. It carries no application, and devices have no data path to S3.
- **Two device types, one OS:** Raspberry Pi 4/5 (arm64) and Intel N100 NUC (x86_64), both on Ubuntu 24.04 LTS Server. Every device has wired Ethernet (its only network), USB, Bluetooth LE and WiFi (scanning only, never connected).
- **Generic devices:** devices carry no application software in their image. Whatever a fleet later runs arrives through Greengrass after enrollment.

A single **management station** is the control point and the devices' only trusted peer. You log in to your own account on the management station and run `iotctl`, which acts with the station's least-privilege AWS role. You never hold device keys. On the workstation you sign in to the lab's AWS account as an IAM user with `aws login` (short-lived credentials, no access keys), and only for setup and teardown.

## How it works

```mermaid
flowchart LR
  Admin((administrator))
  subgraph W["Administrator workstation"]
    IMG["workstation/image.sh<br/>one Ubuntu 24.04 image per device type<br/>(Pi arm64 · NUC amd64)"]
    CS["workstation/hostupdate.sh<br/>package change sets<br/>(.debs to add · packages to remove)"]
  end
  subgraph S["Management station"]
    CTL["iotctl<br/>(iot-management group → iot-fleet)"]
    ENR["enrollment<br/>MQTT/TLS :8884"]
    GW["DNS :53 · NTP :123<br/>TLS pass-through :443/8443/8883<br/>(allow-listed AWS names only)"]
  end
  subgraph D["Edge device: Pi or NUC"]
    subgraph GG["Greengrass nucleus lite"]
      BASE["Base components<br/>SecureTunneling · SystemLogForwarder<br/>HostUpdate (root): change sets, baseline, nucleus lite"]
    end
    subgraph H["Host baseline (edge/host-prep.sh)"]
      FB["iot-firstboot"]
      JA["iot-jobs-agent<br/>check · diag · logs · reboot · rotate<br/>ssh-enable · ssh-disable"]
      SSHD["sshd: off, opened by a job<br/>for a bounded window<br/>(localhost only, iot-admin)"]
      NOUP["no package sources<br/>update timers masked"]
      FW[["nftables: inbound dropped<br/>outbound to management station only"]]
    end
  end
  AWS[("AWS: IoT Core · IoT Jobs · Greengrass<br/>Secure Tunneling · S3 (artifact bucket) · CloudWatch")]
  SNAP[("snapshot.ubuntu.com")]

  Admin -->|builds images| IMG
  Admin -->|builds change sets| CS
  CS -->|fetches pinned packages| SNAP
  CS -.->|committed; published as a<br/>HostUpdate version| CTL
  IMG -.->|written to the device,<br/>with a one-time token| D
  Admin -->|own account| CTL
  FB -.->|first boot only| ENR
  D ==>|all traffic| GW
  GW -->|end-to-end TLS, unchanged| AWS
  CTL -->|deployments · jobs · shell tunnels<br/>short-lived role credentials| AWS
  BASE -.->|tunnel| SSHD
```

- **First boot:** the device generates its device key, CSR and SSH host key locally; the keys never leave it. It connects to the management station over MQTT/TLS (management station CA pinned in the image) using a one-time token: on the Pi's boot partition, the NUC's EFI partition, or a USB stick labelled `IOT-TOKEN`. Then it waits.
  - Nothing happens in AWS until an `iot-management` member approves the request and picks its ring: `Base-Canary` or `Base-Prod`. `iotctl rings` changes it later.
  - The device then receives its certificate and starts Greengrass.
- **Every update to a running device is pushed through AWS.** Platform components arrive in the Base ring's Greengrass deployment. The host itself is updated by the Base component HostUpdate, also through Greengrass: package change sets built on the workstation (the `.deb` files to add or upgrade and the packages to remove), the host baseline, and Greengrass nucleus lite. Devices have no package sources and never start an update themselves. One-off actions (check, reboot, restart Greengrass, certificate rotation) are AWS IoT Jobs, run by the device's jobs agent from a fixed list. The secure tunnel is kept for interactive shells.
- **The management station is the device's only network peer.** The device firewall drops all inbound traffic and allows outbound traffic only to the management station, on every interface. The device names the station by IP. The management station serves the device's DNS, NTP and enrollment, and passes TLS through only to the allow-listed AWS endpoints Greengrass needs, with S3 limited to the fleet's artifact bucket (plus the AWS-owned Greengrass artifact buckets).
  - AWS traffic stays end-to-end TLS between device and AWS, so the management station can route it but cannot read or forge it.
- **One account on the device:** `iot-admin`. It is key-only, and its only key is the management station's, accepted only from localhost (that is, through a secure tunnel).
- **One service account on the management station:** `iot-fleet`. It holds every secret and the AWS role. People use it only through `iotctl`; `sudo` restricts that to the `iot-management` group, and every command is audited with the person's account name.
- **Rings:** every device is in exactly one **Base** ring (`Base-Canary` or `Base-Prod`). Base carries the platform components, SecureTunneling, SystemLogForwarder and HostUpdate, to every device. Rings can mix device types.
- **Pinned, staged releases:** a Base release pins every component version and setting. Greengrass nucleus lite is installed from its pinned `.deb` in the image; later versions, and every package change, are carried by HostUpdate.
  - Each release is deployed unchanged to `Base-Canary` and verified on a canary device of every architecture.
  - Then it is deployed to `Base-Prod`, which only accepts a release that a canary of every architecture has verified.

## The three machines

| Machine | What it is | Who uses it |
|---|---|---|
| **Administrator workstation** | your own Ubuntu laptop, desktop or VM | whoever sets up AWS and the management station, builds the Ubuntu 24.04 images (one per device type), package change sets, component artifacts and enrollment tokens |
| **Management station** | a dedicated Ubuntu 24.04 server or VM (on-premises or EC2) | administrators, through `iotctl`; it is the fleet's only control point |
| **Edge devices** | Raspberry Pi 4/5 and Intel N100 NUCs in the field, updated only through AWS IoT Greengrass and AWS IoT Jobs | nobody logs in directly |

## Documentation

| I want to… | Read |
|---|---|
| Set everything up for the first time, step by step (Step 1.1 to 3.6): my workstation, the AWS account and its resources, and the management station | [docs/FIRST-TIME-SETUP.md](docs/FIRST-TIME-SETUP.md) |
| Understand the security model: keys, certificates, AWS roles and who trusts whom | [docs/SECURITY-MODEL.md](docs/SECURITY-MODEL.md) |
| See exactly how the project uses PKI: CAs, certificate profiles, trust anchors, enrollment binding, renewal and revocation (for readers who know PKI) | [docs/CREDENTIAL.md](docs/CREDENTIAL.md) |
| Build the Pi and NUC images and add a new device to the fleet | [docs/DEVICE-SETUP.md](docs/DEVICE-SETUP.md) |
| Look after running devices and the management station: shell access, host updates, device actions, certificates, retirement, administrators, updates, backup | [docs/DEVICE-MANAGEMENT.md](docs/DEVICE-MANAGEMENT.md) |
| Release the platform components with Greengrass, stage them through the rings, roll back | [docs/RELEASE-MANAGEMENT.md](docs/RELEASE-MANAGEMENT.md) |
| Change the code and test it | [docs/TESTING.md](docs/TESTING.md) |
| Plan the FIPS 140-3 work: which cryptographic modules, modes and evidence a qualified release needs on the devices, the management station and the AWS connections | [docs/FIPS-140-3.md](docs/FIPS-140-3.md) |
| Replace the workstation of an existing lab | [docs/ADD-WORKSTATION.md](docs/ADD-WORKSTATION.md) |
| Reset the devices between test runs, or wipe the whole lab (AWS, workstation, management station, devices) to start again | [docs/LAB-SETUP.md](docs/LAB-SETUP.md) |
| Look up the AWS documentation behind each service the project uses | [docs/AWS-REFERENCES.md](docs/AWS-REFERENCES.md) |
| Fix an error during setup | [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) |

New to the project? Start with [docs/FIRST-TIME-SETUP.md](docs/FIRST-TIME-SETUP.md) and follow it in order. It ends by pointing you to device setup and your first release.

## Repository layout

Each top-level folder holds what runs in one place. `mgt-station/install.sh` copies `mgt-station/`, and nothing else, to the management station.

```
iot-fleet/
├── workstation/                     # ADMINISTRATOR WORKSTATION (runs from the checkout; never installed elsewhere)
│   ├── 1_install_aws-cli.sh … 7_create_iot-deployment-groups.sh
│   │                                #   AWS setup, in order (Steps 2.2 to 2.8). 2_ needs no sign-in and renders the
│   │                                #   policies; 3_ signs in with aws login; 4_ creates the device role, bucket and
│   │                                #   (with --station) the station's role; 5_ to 7_ role alias, device policy, rings
│   ├── teardown-aws.sh              #   lab reset: inventory, or delete the fleet's AWS resources (or only the devices')
│   ├── image.sh                     #   Greengrass pin, image bundle (station's public identity + edge/host-prep.sh)
│   ├── hostupdate.sh                #   package change sets for HostUpdate (packages to add, upgrade or remove)
│   ├── write-token.sh, write-tokens.sh   # enrollment tokens onto Pi boot partitions, NUC EFI partitions or IOT-TOKEN sticks
│   ├── image/                       #   base-images.lock, greengrass/artifacts.lock, build-image.sh
│   ├── components/build-artifact.sh #   self-contained per-architecture component artifacts from pinned Ubuntu packages
│   ├── lib/                         #   common.sh, adminfleet.py, policy.sh (renders every policy; no AWS), tokencard.sh
│   └── env.sh, build/, iam/ ...     #   generated by the steps (not committed)
├── mgt-station/                     # MANAGEMENT STATION (installed as /opt/iot-fleet)
│   ├── install.sh                   #   installs/updates the station (root)
│   ├── iotctl                       #   the administration command (runs as iot-fleet)
│   ├── renew-certs.sh               #   issues and renews the station's certificates (root; daily timer)
│   ├── station.env.example          #   station configuration template
│   ├── ops/                         #   what iotctl runs: release, enroll, rings, device, rotate, retire, tunnel, status, policy ...
│   ├── lib/                         #   common.sh, stationfleet.py (manifests, deployments, recipes), enrollsvc.py
│   │                                #   (tokens, queue, MQTT listener), stationlib.py (station config), iot.sh, jobs.sh, tunnel.sh
│   ├── services/                    #   the registry: one folder per component set (this branch ships only base)
│   │   └── base/                    #     platform components (SecureTunneling, SystemLogForwarder, HostUpdate) for every device
│   │       └── components/com.ne2z.platform.HostUpdate/   # host updates: change sets, states/, apply script, nucleus zips (host-prep.sh is placed here by mgt-station/install.sh)
│   └── bin/                         #   prebuilt localproxy and aws_signing_helper (Ubuntu 24.04 x86-64)
├── shared/                          # USED BY BOTH, role-neutral only
│   └── lib/                         #   common.sh, fleetlib.py (service registry, device and artifact policies, linter), policy.sh
├── edge/                            # EDGE DEVICES (nothing here runs on the workstation or the station)
│   └── host-prep.sh                 #   the baseline (account, firewall, sshd, first-boot and jobs agents, helpers), built into images
├── tests/                           # tests/run.sh: everything, with fake AWS/ssh/localproxy
└── docs/
```

**Shared code lives once, in `shared/`.** It holds only what has no role in it, so reusing it never hands the administrator workstation the station's powers or the station the administrator's. Each role adds its own half on top:

| Shared (`shared/lib/`) | Administrator half (`workstation/lib/`) | Station half (`mgt-station/lib/`) |
|---|---|---|
| `shared/lib/common.sh`: logging, `load_env`, hashing, validation | `workstation/lib/common.sh`: `bootstrap_env`, default `env.sh` | `mgt-station/lib/common.sh`: rings, things, approvals, state directories, default `station.env` |
| `fleetlib.py`: service registry, device, artifact and Greengrass-role policies, the policy linter | `adminfleet.py`: station role and its trusts | `stationfleet.py`: release manifests, deployments, recipes |
| `shared/lib/policy.sh`: render a list of policy kinds | `workstation/lib/policy.sh`: renders every policy | `mgt-station/ops/policy.sh`: renders the device and artifact policies only |

The workstation runs from the checkout and reads `shared/` beside it. `mgt-station/install.sh` copies `shared/lib/` to `/opt/iot-fleet/shared/lib/`. `tests/test_layout.sh` fails if `shared/` names anything role-specific or either role carries the other's code. The device baseline has one source, `edge/host-prep.sh`: `workstation/image.sh` builds it into images, and `mgt-station/install.sh` places it in the HostUpdate component on the station, so there is no copy to keep in step. `tests/test_layout.sh` checks that `shared/` names nothing role-specific, that neither role carries the other's code, and that no copy of `host-prep.sh` is committed.

On the management station: code in `/opt/iot-fleet` (read-only), state and secrets in `/var/lib/iot-fleet` (iot-fleet only), configuration in `/etc/iot-fleet`, CA keys in `/etc/iot-fleet/private` (root only), public identity for device images in `/etc/iot-fleet/public` (fetched by the workstation; the station builds no images), audit log in `/var/log/iot-fleet/audit.log`.
