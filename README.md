# IoT Fleet

A fleet of edge devices managed with **AWS IoT Greengrass nucleus lite**.
- **Scope of this branch (`management-station`):** setting up the AWS services and building the management station, then onboarding and managing edge devices: enrollment, identity and certificates, release rings, remote actions, shell access and retirement. Out of scope: preparing the administrator's own machine, and building edge devices (their OS, image and baseline). Devices are assumed to already meet the [onboarding requirements](docs/ONBOARDING.md#device-requirements).
- **Application-neutral:** it carries no application, and devices have no data path to S3.
- **Two device types, one OS:** Raspberry Pi 4/5 (arm64) and Intel N100 NUC (x86_64), both on Ubuntu 24.04 LTS Server. Every device has wired Ethernet (its only network), USB, Bluetooth LE and WiFi (scanning only, never connected).
- **Generic devices:** devices carry no application software. Whatever a fleet later runs arrives through Greengrass after enrollment.

A single **management station** is the control point and the devices' only trusted peer. Administrators log in to their own accounts on the management station and run `iotctl`. People never hold device keys. The fleet runs in its own AWS member account. Operators can view the fleet, a small group can stop things in an emergency, and administrators hold `AdministratorAccess` as a standing assignment: tracked, not gated, because every administrator session sends an alert. A service control policy lets only the management station deploy to the devices or issue their certificates.

## How it works

```mermaid
flowchart LR
  Admin((administrator))
  subgraph A["AWS setup (scripts in aws/)"]
    SETUP["roles · policies · rings<br/>guardrails · alerts"]
  end
  subgraph S["Management station"]
    CTL["iotctl<br/>(iot-management group → iot-fleet)"]
    ENR["enrollment<br/>MQTT/TLS :8884"]
    GW["DNS :53 · NTP :123<br/>TLS pass-through :443/8443/8883<br/>(allow-listed AWS names only)"]
  end
  subgraph D["Edge device: Pi or NUC"]
    subgraph GG["Greengrass nucleus lite"]
      BASE["Base components<br/>SecureTunneling · SystemLogForwarder"]
    end
    subgraph H["Host baseline (edge/host-prep.sh)"]
      FB["iot-firstboot"]
      JA["iot-jobs-agent<br/>check · reboot · rotate"]
      SSHD["sshd (localhost only)<br/>iot-admin"]
      NOUP["no package sources<br/>update timers masked"]
      FW[["nftables: inbound dropped<br/>outbound to management station only"]]
    end
  end
  AWS[("AWS: IoT Core · IoT Jobs · Greengrass<br/>Secure Tunneling · CloudWatch")]

  Admin -->|runs once| SETUP
  SETUP -->|creates| AWS
  Admin -->|own account| CTL
  FB -.->|first boot only,<br/>with a one-time token| ENR
  D ==>|all traffic| GW
  GW -->|end-to-end TLS, unchanged| AWS
  CTL -->|deployments · jobs · shell tunnels<br/>short-lived role credentials| AWS
  BASE -.->|tunnel| SSHD
```

- **First boot:** the device generates its device key, CSR and SSH host key locally; the keys never leave it. It connects to the management station over MQTT/TLS (management station CA already on the device) using a one-time token: on the Pi's boot partition, the NUC's EFI partition, or a USB stick labelled `IOT-TOKEN`. Then it waits.
  - Nothing happens in AWS until an `iot-management` member approves the request and picks its ring: `Base-Canary` or `Base-Prod`. `iotctl rings` changes it later.
  - The device then receives its certificate and starts Greengrass.
- **Every update to a running device is pushed through AWS.** Platform components arrive in the Base ring's Greengrass deployment. One-off actions (check, reboot, restart Greengrass, certificate rotation) are AWS IoT Jobs, run by the device's jobs agent from a fixed list. The secure tunnel is kept for interactive shells.
- **The management station is the device's only network peer.** The device firewall drops all inbound traffic and allows outbound traffic only to the management station, on every interface. The device names the station by IP. The management station serves the device's DNS, NTP and enrollment, and passes TLS through only to the allow-listed AWS endpoints Greengrass needs, with S3 limited to any AWS-owned Greengrass artifact buckets you list.
  - AWS traffic stays end-to-end TLS between device and AWS, so the management station can route it but cannot read or forge it.
- **One account on the device:** `iot-admin`. It is key-only, and its only key is the management station's, accepted only from localhost (that is, through a secure tunnel).
- **One service account on the management station:** `iot-fleet`. It holds every secret and the AWS role. People use it only through `iotctl`; `sudo` restricts that to the `iot-management` group, and every command is audited with the person's account name.
- **Rings:** every device is in exactly one **Base** ring (`Base-Canary` or `Base-Prod`). Base carries the platform components, SecureTunneling and SystemLogForwarder, to every device. Rings can mix device types.
- **Pinned, staged releases:** a Base release pins every component version. Greengrass nucleus lite is part of the device requirements.
  - Each release is deployed unchanged to `Base-Canary` and verified on a canary device of every architecture.
  - Then it is deployed to `Base-Prod`, which only accepts a release that a canary of every architecture has verified.

## The machines

| Machine | What it is | Who uses it |
|---|---|---|
| **Administrator machine** | any Linux shell with a clone of this repository and an AWS CLI with SSO profiles `fleet` and `fleet-org` (not set up by this project) | whoever sets up AWS (the scripts in `aws/`) and the management station |
| **Management station** | a dedicated Ubuntu 24.04 server or VM (on-premises or EC2) | administrators, through `iotctl`; it is the fleet's only control point |
| **Edge devices** | Raspberry Pi 4/5 and Intel N100 NUCs in the field, assumed ready to onboard, then managed only through AWS IoT Greengrass and AWS IoT Jobs | nobody logs in directly |

## Documentation

| I want to… | Read |
|---|---|
| Set everything up for the first time, step by step (Step 1.1 to 4.2): the AWS console, the AWS resources and the management station | [docs/FIRST-TIME-SETUP.md](docs/FIRST-TIME-SETUP.md) |
| Get just the setup steps for AWS and the management station, without the explanations | [docs/QUICK-START.md](docs/QUICK-START.md) |
| Understand the security model: keys, certificates, AWS roles and who trusts whom | [docs/SECURITY-MODEL.md](docs/SECURITY-MODEL.md) |
| See exactly how the project uses PKI: CAs, certificate profiles, trust anchors, enrollment binding, renewal and revocation (for readers who know PKI) | [docs/CREDENTIAL.md](docs/CREDENTIAL.md) |
| Onboard a device that already meets the requirements: token, approval, verification | [docs/ONBOARDING.md](docs/ONBOARDING.md) |
| Look after running devices and the management station: shell access, device actions, certificates, retirement, administrators, updates, backup | [docs/DEVICE-MANAGEMENT.md](docs/DEVICE-MANAGEMENT.md) |
| Release the platform components with Greengrass, stage them through the rings, roll back | [docs/RELEASE-MANAGEMENT.md](docs/RELEASE-MANAGEMENT.md) |
| Change the code and test it | [docs/TESTING.md](docs/TESTING.md) |
| Wipe a lab installation (AWS, administrator machine, management station, devices) to start again from scratch | [docs/LAB-SETUP.md](docs/LAB-SETUP.md) |
| Look up the AWS documentation behind each service the project uses | [docs/AWS-REFERENCES.md](docs/AWS-REFERENCES.md) |
| Fix an error during setup | [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) |

New to the project? Start with [docs/FIRST-TIME-SETUP.md](docs/FIRST-TIME-SETUP.md) and follow it in order. It ends by pointing you to device onboarding and your first release.

## Repository layout

Each top-level folder holds what runs in one place. `mgt-station/install.sh` copies `mgt-station/`, and nothing else, to the management station.

```
iot-fleet/
├── aws/                             # AWS SETUP (runs from the checkout on the administrator machine; never installed elsewhere)
│   ├── 3_create_folder-n-environment.sh … 9_create_access-controls.sh
│   │                                #   AWS setup in the fleet account, in order (your SSO login)
│   ├── setup-org.sh                 #   Organization setup in the management account: permission sets, SCP, org trail, alerts
│   ├── lib/                         #   access.sh; copies of common.sh, fleetlib.py, policy.sh
│   └── env.sh, build/, iam/ ...     #   generated by the steps (not committed)
├── mgt-station/                     # MANAGEMENT STATION (installed as /opt/iot-fleet)
│   ├── install.sh                   #   installs/updates the station (root)
│   ├── iotctl                       #   the administration command (runs as iot-fleet)
│   ├── renew-certs.sh               #   issues and renews the station's certificates (root; daily timer)
│   ├── station.env.example          #   station configuration template
│   ├── ops/                         #   what iotctl runs: release, enroll, rings, device, rotate, retire, tunnel, status, policy ...
│   ├── lib/                         #   common.sh, fleetlib.py (registry, policies, deployments), enrollsvc.py
│   │                                #   (tokens, queue, MQTT listener), stationlib.py (station config), iot.sh, jobs.sh, tunnel.sh
│   ├── services/                    #   the registry: one folder per component set (this branch ships only base)
│   │   └── base/                    #     platform components (SecureTunneling, SystemLogForwarder) for every device
│   └── bin/                         #   prebuilt localproxy and aws_signing_helper (Ubuntu 24.04 x86-64)
├── edge/                            # DEVICE REQUIREMENTS (reference only; nothing here runs on the administrator machine or the station)
│   └── host-prep.sh                 #   the device baseline (account, firewall, sshd, first-boot and jobs agents, helpers)
├── tests/                           # tests/run.sh: everything, with fake AWS/ssh/localproxy
└── docs/
```

**Shared files are copied, not shared.** Each folder is self-contained, so a few files exist twice and must stay identical. `tests/test_layout.sh` fails, and prints the `cp` command, if they differ:

| File | Copies |
|---|---|
| `common.sh` | `mgt-station/lib/`, `aws/lib/` |
| `fleetlib.py` | `mgt-station/lib/`, `aws/lib/` |
| `policy.sh` | `mgt-station/ops/policy.sh`, `aws/lib/policy.sh` |

On the management station: code in `/opt/iot-fleet` (read-only), state and secrets in `/var/lib/iot-fleet` (iot-fleet only), configuration in `/etc/iot-fleet`, CA keys in `/etc/iot-fleet/private` (root only), public identity that devices need in `/etc/iot-fleet/public`, audit log in `/var/log/iot-fleet/audit.log`.
