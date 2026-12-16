# Onboarding edge devices

This document covers turning a device that already meets the requirements below into an enrolled, managed edge device: creating its enrollment token, approving its request and verifying the result. You need a finished [first-time setup](FIRST-TIME-SETUP.md).

**Out of scope here:** building the device, its operating system image or its baseline, and the physical work of putting the token on it. Devices are assumed to be ready. What "ready" means is the next section.

## Device requirements

A device can be onboarded only if it already has all of the following. `edge/host-prep.sh` is the reference for the baseline: `sudo bash edge/host-prep.sh check` reports every difference on a device.

- **Hardware and OS:** a Raspberry Pi 4 or 5 (aarch64) or an Intel N100 NUC (x86_64), wired Ethernet, at least 1 GB RAM, Ubuntu 24.04 LTS Server, 64-bit.
- **Accounts and SSH:** one administrative account, `iot-admin`, which accepts only the management station's `iot-fleet` SSH public key, and only from localhost (through a secure tunnel).
- **Firewall:** all inbound traffic dropped; outbound allowed only to the management station.
- **Greengrass:** Greengrass nucleus lite installed for the device's architecture.
- **Trust:** the management station CA certificate (for enrollment), and Amazon Root CA 1 (for AWS).
- **Station settings:** `station.conf` from the management station (its address, `STATION_EDGE_IP`), so the device names the station by IP and never queries any other DNS server. The station publishes `station.conf`, `station-ca.pem` and `station-key.pub` in `/etc/iot-fleet/public/` (readable by anyone, no secrets). They change when the station's SSH key, CA or address changes ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#management-station-key-or-ca-change)).
- **First-boot enrollment agent and jobs agent:** installed and enabled, as `edge/host-prep.sh` sets up.
- **No identity yet:** no device keys, no certificates, no token. The device creates its own keys on first boot.
- **Token location:** the device reads its one-time token from the first of these that exists: the Pi's boot partition (`system-boot`), the NUC's EFI partition, a USB stick labelled `IOT-TOKEN`. The file is named `iot-enroll.token` and holds the single token line printed by `iotctl token create`. The device destroys it once enrolled.
- **NUC firmware:** UEFI only, internal disk first in the boot order, clock correct to the minute (TLS checks fail on a far-off clock before NTP from the station takes over), wired Ethernet built into the board (the thing name derives from the first built-in wired NIC).

The management station must be reachable from the device on TCP 443, 8443, 8883 and 8884 and UDP 53 and 123.

## Steps at a glance

| Step | Where | What |
|---|---|---|
| 1 | management station | create an enrollment token |
| 2 | (you) | get the token onto the device (see the token location above) |
| 3 | device, then management station | boot the device, approve its request |
| 4 | management station | verify the enrollment |

## How a device joins the fleet

Each device gets its identity on its first boot:

1. The device derives its thing name from its hardware: `edge-rpi-<last 8 hex digits of the Pi serial>`, or `edge-nuc-<8 hex digits of sha256(SMBIOS UUID, board serial, built-in Ethernet MAC)>`. The MAC is included because cheap N100 boards often share an SMBIOS UUID.
2. It generates its own private key, a CSR (certificate signing request) and an SSH host key. The keys never leave the device.
3. It connects to the management station's enrollment service over MQTT/TLS. It checks the station against the station CA it already holds, and logs in with the one-time token.
4. It asks to be enrolled, reporting its OS, architecture and platform, then waits. **Nothing happens in AWS yet.**
5. An administrator checks the request on the management station and approves it into its ring. Only then does AWS IoT issue the device's certificate from its CSR.
6. The device collects its certificate, starts Greengrass, receives its ring's deployments, and from then on is managed only through AWS: Greengrass deployments (platform components), AWS IoT Jobs (reboots, checks, certificate rotation) and, for interactive shells, secure tunnels opened from the management station.

See [Who proves what, and how](SECURITY-MODEL.md#who-proves-what-and-how) for how the keys and certificates fit together.

---

## 1. Create tokens (management station)

Each device needs a **one-time enrollment token**. It is a password for a single enrollment: the station creates it and keeps only a hash, and the device presents it on first boot. Each token is printed once and never again. The note is how you will recognise the device when it asks to enroll, so say where it goes (letters, digits, spaces and `._:/-` only).

```bash
iotctl token create --note "rack 2 card 7"                                     # one device
for n in 1 2 3; do iotctl token create --note "batch 2026-12-04 card $n"; done  # several: label them 1, 2, 3
```

- Tokens are single-use and expire after 14 days by default (`--expires-days N`, 1 to 90).
- The station keeps only hashes. Housekeeping commands (`token list`, `token revoke`, `token purge`) are in [DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#enrollment-tokens).
- Tokens you don't use stay valid until they expire; revoke them with `iotctl token revoke <id>`.

## 2. Place the token on the device

Put the token line in the file `iot-enroll.token` at one of the token locations in [Device requirements](#device-requirements). How you do this is up to you and outside this repository. A device with a missing, expired or malformed token fails without any message: it has no screen. Check `iotctl token list` and the enrollment log if it never appears.

## 3. Boot and approve (device, then management station)

Connect the wired network and power the device on. It moves the token off its storage, generates its keys and asks to be enrolled. Then, on the management station:

```bash
iotctl enroll queue                            # thing, token, SSH host key fingerprint, OS, last seen
iotctl enroll show edge-rpi-1a2b3c4d
iotctl enroll approve edge-rpi-1a2b3c4d --base Base-Canary
                                               # ◀ APPROVAL POINT: type edge-rpi-1a2b3c4d:Base-Canary
```

- **The thing name** comes from the hardware. `enroll show` also shows the reported platform (`rpi4`, `rpi5` or `nuc`).
- **Before approving,** check that the token id and note match the device you prepared. `enroll show` displays who created the token and its note.
- **Approving:**
  - checks the OS, architecture and platform the device reported against the supported targets: an `edge-rpi-…` must report `aarch64`, an `edge-nuc-…` `x86_64`
  - issues the certificate from the device's CSR, binds it exclusively to the thing, records its `platform` and `arch` as thing attributes, adds the thing to its ring, and pins the device's SSH host key
  - releases the certificate to the device
- **Which ring:** `--base` is required: exactly one of `Base-Canary` or `Base-Prod`. Move it later with `iotctl rings add <thing> <ring>` ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#change-a-devices-rings)). Enroll new devices into `Base-Canary` unless you have a reason not to. `Base-Prod` also requires `--approve-production`.
- **Refusals:** a request whose thing name is already in use, already in another group, or claimed by two tokens is refused or held as a conflict. `iotctl enroll reject <thing|token> --reason …` closes a request and revokes its token.
- **Retries:** an interrupted approval is safe to re-run; it never creates a second active certificate.

## 4. Verify the enrollment (management station)

```bash
iotctl enroll verify edge-rpi-1a2b3c4d          # after the device picked up its certificate (up to about 10 min)
iotctl status edge-rpi-1a2b3c4d                 # deployments and installed components
```

The device destroys its token once enrolled. It then runs whatever releases are deployed to its ring. If the ring has no deployment yet, the device waits; publish and deploy one with [RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md#your-first-release).

## Network at first boot

From its first boot, a device talks only to the management station, and only over wired Ethernet: WiFi is never associated. The device names the station by its IP address (`STATION_EDGE_IP`, published as `STATION_HOST` in `station.conf`), so it never sends a DNS query to any server but the station's. The only other traffic is DHCP and IPv6 neighbor discovery on the local link, which bring the network up.

## Troubleshooting

| Symptom | Check |
|---|---|
| Device never appears in `iotctl enroll queue` | Is the token in `iot-enroll.token` at a token location, and not expired (`iotctl token list`)? Is the wired network connected (WiFi is never used)? Can the device reach the management station on 8884? Check `journalctl -u iot-enrolld` and the mosquitto log on the management station |
| Request shows `conflict` | Two tokens claimed one thing, or a device changed its CSR. Reject the wrong one with `iotctl enroll reject <token> --reason …` |
| NUC enrolled under a new thing name after a hardware change | The name comes from the SMBIOS UUID, board serial and built-in NIC MAC. A replaced board is a new device: retire the old thing ([DEVICE-MANAGEMENT.md](DEVICE-MANAGEMENT.md#retire-a-device)) and enroll it again |
| Approved, but `verify` says `NOT_REGISTERED` | The device checks back every 30 s, backing off to 10 min. Then check that Greengrass can reach AWS through the management station (nginx stream log `/var/log/nginx/iot-fleet-stream.log`) |
