# Device management

This document covers looking after the fleet once it is running: the edge devices, Raspberry devices and NUCs alike (shell access, device actions, certificates, retirement), and the management station itself (administrators, audit, updates, keys, certificates and recovery). Platform releases to the devices are in [RELEASE-MANAGEMENT.md](RELEASE-MANAGEMENT.md).

Every command runs as `iotctl …` from your own account on the management station. You must be in the `iot-management` group. Each command is written to the audit log with your account name.

## Command overview

| Workflow | Commands | Approval / rollback points |
|---|---|---|
| **Enrollment tokens** | `iotctl token create [--expires-days N] [--note …]`, `token list`, `token revoke <id>`, `token purge` | The secret is printed once; the management station stores only hashes. Revoking deletes the broker login |
| **Status** | `iotctl status <thing>`, `iotctl health <thing>`, `iotctl data <thing>` | Read-only |
| **Shell on a device** | `iotctl tunnel ssh <thing> [--minutes N]`, `tunnel list [<thing>]`, `tunnel close <tunnel-id>` | Opens a session as `iot-admin`, the device's only account, checking the pinned host key. The management station key is used on your behalf, with no forwarding and no escape character. The tunnel closes on exit |
| **Change a device's rings** | `iotctl rings show <thing>`, `rings add <thing> <ring> [--approve-production]` | Asks you to type `<thing>:add:<ring>`. The new ring is added before the old one is left. Every device keeps exactly one Base ring. Recorded in `enrollments/<thing>/rings.tsv` |
| **Device actions** | `iotctl device check\|reboot\|restart-greengrass <thing>`, `device reboot --ring <ring>`, `device jobs <thing>`, `device job <id>`, `device cancel <id>` | AWS IoT Jobs, run by the device's `iot-jobs-agent` from a fixed list of actions. `check` changes nothing. Others ask you to type `<thing>:<action>`; a production ring needs `--approve-production` |
| **Rotate a certificate** | `iotctl rotate start <thing>` → `rotate verify` → `rotate finalize` → `rotate verify` | Runs over AWS IoT Jobs. The device makes the new key. If Greengrass doesn't reconnect, the device restores the previous pair itself. The old certificate stays ACTIVE until `finalize`, then INACTIVE (reversible); `rotate rollback` undoes. Use `rotate inventory` for expiry |
| **Revoke on compromise** | `iotctl rotate revoke <thing> <cert-id>` | Immediate and irreversible |
| **Retire a device** | `iotctl retire <thing>` (preview) → `iotctl retire <thing> --apply --confirm <thing>` | Revokes certificates, removes associations, ring membership and the core device, closes tunnels, unpins the host key and closes the enrollment record. Safe to re-run |
| **Administrators** | `usermod -aG iot-management <user>` / `gpasswd -d <user> iot-management` (root) | Removing someone takes one step and needs no device change |
| **Station certificates** | `iotctl station certs`, `iotctl station renew-certs [--force]` | Renewal is automatic (daily timer); these show status and renew on demand |
| **Audit** | `iotctl audit [N]`, `/var/log/iot-fleet/audit.log`, syslog `iotctl` | Every command, with the person's account name. Tunnels, deployments and approvals are also tagged with it in AWS |

---

## The edge devices

Everything in this section works the same on a Raspberry Pi (`edge-rpi-…`) and a NUC (`edge-nuc-…`).

### Check a device

```bash
iotctl status edge-rpi-1a2b3c4d                 # deployments and installed components
iotctl health edge-rpi-1a2b3c4d                 # core device status and recent logs
```

### Shell on a device

```bash
iotctl tunnel ssh edge-rpi-1a2b3c4d             # opens a secure tunnel and an SSH session as iot-admin
```

The device accepts SSH only from localhost, so the only way in is through an AWS IoT secure tunnel opened by the management station. The session checks the device's host key, pinned at enrollment. `iot-admin` has `sudo`.

In the session, a service's components run as `ggc_user` from Greengrass's work folders, and keep their data under `/var/lib/iot-services/<service>/`. `sudo journalctl -u 'ggl.*'` shows Greengrass and component logs.

### Enrollment tokens

Creating tokens is part of [device onboarding](ONBOARDING.md#1-create-tokens-management-station). Housekeeping:

```bash
iotctl token list                              # every token and its status
iotctl token revoke <id>                       # an unused token you no longer need
iotctl token purge                             # mark tokens past their expiry date as expired
```

### Change a device's rings

A device's ring decides which Base release it follows (canary or production). Enrollment sets it; afterwards change them here. Only membership changes: the device keeps its certificate and host key.

```bash
iotctl rings show edge-rpi-1a2b3c4d                            # its Base ring
iotctl rings add  edge-rpi-1a2b3c4d Base-Prod --approve-production   # ◀ type edge-rpi-1a2b3c4d:add:Base-Prod; leaves Base-Canary
```

- **Rules:** every device is in exactly one Base ring. Adding a ring replaces the current one: the new ring is added first, then the old one is left, so the device is never without a Base ring. `Base-Prod` needs `--approve-production`.
- **There is no remove.** The Base ring carries the secure tunnel and host updates. Retire the device instead.
- **Only enrolled devices** (`iotctl enroll verify` passed) can be changed, and a device in a group that is not a fleet ring, or in no Base ring or two, is refused until that is sorted out by hand.
- **When it takes effect:** Greengrass applies the new set of deployments on the device's next deployment check. Check with `iotctl status <thing>`.
- **Record:** each change is appended to `/var/lib/iot-fleet/enrollments/<thing>/rings.tsv` (time, action, ring, ring left, who) as well as the audit log.

### Device actions

One-off actions go to the device as AWS IoT Jobs. The device's `iot-jobs-agent` (client ID `<thing>#jobs`, the device's own certificate) accepts only jobs whose ID starts with `iotfleet-` and whose action is on its fixed list. It never runs arbitrary commands. Only the management station can create jobs.

```bash
iotctl device check   edge-rpi-1a2b3c4d             # read-only: drift, host update, reboot_required, nucleus, OS, arch
iotctl device reboot  edge-rpi-1a2b3c4d             # ◀ type edge-rpi-1a2b3c4d:reboot; waits for the next boot
iotctl device reboot  --ring Base-Canary            # ◀ type Base-Canary:reboot; 10 per minute, stops at 20% failures
iotctl device restart-greengrass edge-rpi-1a2b3c4d
iotctl device jobs    edge-rpi-1a2b3c4d             # its fleet jobs and their status
iotctl device job     <job-id>
iotctl device cancel  <job-id>                      # ◀ type <job-id>:cancel
```

A device that is offline runs the job when it reconnects; `--wait SECONDS` only limits how long the command watches. A reboot completes when the device reports from a new boot. Rebooting a production ring needs `--approve-production`. Each job is recorded in `/var/lib/iot-fleet/jobs/jobs.tsv` as well as the audit log.

### Certificates

Each device's certificate proves its identity to AWS. Rotation replaces it with a new one, made from a new private key that the device generates itself:

```bash
iotctl rotate inventory                        # every device certificate and its expiry
iotctl rotate start    edge-rpi-1a2b3c4d        # job: device makes a new key; AWS issues a certificate; job: device switches
iotctl rotate verify   edge-rpi-1a2b3c4d        # the device reconnected with the new certificate
iotctl rotate finalize edge-rpi-1a2b3c4d        # old certificate → INACTIVE; the device destroys the old key
iotctl rotate verify   edge-rpi-1a2b3c4d
```

Rotation runs over AWS IoT Jobs: the device returns a CSR (the key never leaves it), and the certificate goes back in a second job. If the device is offline, run `start` again later: it resumes the same jobs. If Greengrass doesn't reconnect with the new certificate, the device restores the previous pair itself. If anything looks wrong after `start`, run `iotctl rotate rollback <thing>` **before** `finalize`: it reactivates the previous certificate, deactivates the new one and puts the previous key pair back on the device. After `finalize` the previous key no longer exists on the device. `iotctl rotate inventory --days N` flags certificates expiring within N days (default 60).

#### Certificate compromise

1. Run `iotctl rotate revoke <thing> <cert-id>`. This is immediate and irreversible, and the device also loses its tunnel path. If the management station is down, a member of `IoTFleetBreakGlass` can revoke the certificate in the AWS console instead ([break-glass](FIRST-TIME-SETUP.md#break-glass-when-the-management-station-is-down)).
2. Either retire the device (`iotctl retire <thing> --apply --confirm <thing> --skip-drain`), or reset it and enroll it again with a new token.
3. Review CloudTrail for the device's certificate and thing.

### Retire a device

`iotctl retire <thing>` is read-only by default. It previews:
- the certificates, and refuses if any certificate is shared with another thing
- the ring groups and the core device record
- any open tunnels and the pinned host key

`iotctl retire <thing> --apply --confirm <thing>` takes these steps, and re-running it finishes any partial state:
1. revokes the identity
2. removes associations and records
3. closes tunnels
4. unpins the host key
5. closes the enrollment record and revokes its token if one is still open

**Returned hardware:** wipe and rebuild the device's storage before reuse. For disposal, physically destroy it. Flash storage cannot be reliably wiped file by file.

---

## The management station

### Administrators

```bash
sudo usermod -aG iot-management alice          # add: alice logs out and back in, then can run iotctl
sudo gpasswd -d alice iot-management           # remove: takes effect immediately
```

Removing someone is one step. Nothing on the devices changes, because people never hold device keys, and `iotctl` uses the station's own AWS role, not theirs.

**AWS console access** is separate, and managed in IAM Identity Center by group membership: `IoTFleetOperators` (read-only) and `IoTFleetBreakGlass` (emergency stop only). Members of `IoTFleetAdmins` hold `AdministratorAccess` on the fleet account, and every session sends an alert ([FIRST-TIME-SETUP.md, Part 4](FIRST-TIME-SETUP.md#part-4-track-administrator-access)). Even then, the fleet's service control policy keeps deployments, device certificates and tunnels to the management station. Every group-membership change sends an alert email.

### Audit

```bash
iotctl audit 50                                # last 50 entries
```

Every `iotctl` command is written to `/var/log/iot-fleet/audit.log` and to syslog (tag `iotctl`) with the person's account name. Tunnels, deployments and approvals are also tagged with it in AWS.

### Update the management station's code

The management station runs a read-only copy of this repository from `/opt/iot-fleet`. To update it, pull the new code into the management station's clone and re-run the installer:

```bash
cd ~/iot-fleet && git pull
sudo mgt-station/install.sh --env station.env
```

Re-running `install.sh` is safe: it copies the code, re-renders the configuration from `station.env`, and keeps the CAs, keys, tokens, endpoints and state. Test changes on the administrator machine first ([TESTING.md](TESTING.md)).

The clone's `station.env` is the master copy. `install.sh` copies it over `/etc/iot-fleet/station.env` on every run, so edit the clone's copy, never the one in `/etc`.

### Management station key or CA change

Every device's `iot-admin` accepts exactly one key: the management station's.

To replace the management station SSH key:
1. Add the new public key to each device as a second accepted line (device baseline, outside this repository's scope).
2. Switch the management station to the new key, then re-run `mgt-station/install.sh` so it republishes the public key in `/etc/iot-fleet/public/`.
3. Remove the old line from each device.

The device baseline accepts exactly one localhost-only key, so this is the one change that needs a deliberate two-step edit. Devices onboarded afterwards must be given the new key ([ONBOARDING.md](ONBOARDING.md#device-requirements)).

The station CA matters only for enrollment: re-run `mgt-station/install.sh` to republish the CA in `/etc/iot-fleet/public/`, and give the new CA to devices that are not yet enrolled. Enrolled devices are unaffected.

### Certificates on the management station

The management station has two CAs of its own and two certificates they sign. The CA keys are kept in `/etc/iot-fleet/private`, readable only by root: not even the `iot-fleet` service account can read them.

| Certificate | Lifetime | Used for | Renewal |
|---|---|---|---|
| Station CA (`/etc/iot-fleet/station-ca.pem`) | 10 years | signs the enrollment broker's certificate; held by devices before enrollment | give the new CA to un-enrolled devices ([above](#management-station-key-or-ca-change)) |
| Enrollment broker server certificate (`/etc/iot-fleet/mqtt/server.crt`) | 825 days | Devices check it when they enroll | **automatic** |
| Roles Anywhere CA (`/etc/iot-fleet/rolesanywhere-ca.pem`) | 10 years | AWS trusts it, as the trust anchor, to vouch for the management station | not needed within its lifetime |
| Roles Anywhere client certificate (`/var/lib/iot-fleet/rolesanywhere/current/`, `CRED_MODE=rolesanywhere` only) | 365 days | the management station's AWS sign-in | **automatic** |

**How automatic renewal works.** A systemd timer, `iot-fleet-renew-certs.timer`, runs `mgt-station/renew-certs.sh renew` as root once a day. It renews a certificate when fewer than 30 days remain, and does nothing otherwise. Renewal happens entirely on the management station: AWS and the devices trust the CAs, not the individual certificates, so nothing changes in AWS and no administrator credentials are needed.

- **Roles Anywhere client certificate:** a new private key and certificate are made, then tried against AWS first (`aws sts get-caller-identity` as `iot-fleet`). Only if AWS accepts them does the management station switch to them, in one step. The previous pair is kept. If AWS refuses the new pair or can't be reached, the current pair stays in use and the timer tries again the next day.
- **Enrollment broker certificate:** reissued, then mosquitto is restarted. It is also reissued straight away when the management station's address (`STATION_HOST`, `STATION_EDGE_IP`) changes.
- **Every renewal and failure** is written to the audit log (`/var/log/iot-fleet/audit.log`) and to syslog (tag `iot-fleet-renew-certs`).

**Commands:**

```bash
iotctl station certs                           # each certificate, its expiry and its state
iotctl station renew-certs                     # renew now whatever is due (what the timer does)
iotctl station renew-certs --force             # renew both now, due or not
systemctl list-timers iot-fleet-renew-certs.timer   # when the timer last ran and runs next
journalctl -u iot-fleet-renew-certs.service    # the timer's output
```

**If renewal stops working,** every `iotctl` command (except `iotctl station …` and `iotctl help`) prints a warning once a certificate has fewer than 21 days left: the timer has then failed for 9 days in a row. Run `iotctl station certs` to see which certificate, and `journalctl -u iot-fleet-renew-certs.service` to see why. A Roles Anywhere renewal that AWS keeps refusing usually means the trust anchor in AWS no longer matches `/etc/iot-fleet/rolesanywhere-ca.pem`.

**If a certificate has already expired,** run `iotctl station renew-certs`. An expired Roles Anywhere certificate can still be renewed: the new pair is signed locally by the station's own CA, so no working AWS credentials are needed. AWS must be reachable, though, because the new pair is tested against it before the station switches to it.

**Replacing the Roles Anywhere CA** (not needed within its 10 years) changes what AWS trusts, so it needs Step 2.6 again from the administrator machine ([FIRST-TIME-SETUP.md, Step 3.5](FIRST-TIME-SETUP.md#step-35-roles-anywhere-handoff-on-premises-vm-only)), with an `AdministratorAccess` session ([Administrator access for later changes](FIRST-TIME-SETUP.md#administrator-access-for-later-changes)). There is no automated procedure for it.

### Backup and recovery

`/var/lib/iot-fleet` and `/etc/iot-fleet` hold the management station's secrets and state: the SSH key every device trusts, the enrollment records and the Roles Anywhere client key in `/var/lib/iot-fleet`, and the two CA keys in `/etc/iot-fleet/private`. Back up both directories, encrypted, including `/etc/iot-fleet/private`, which only root can read. If the CA keys are lost, `install.sh` refuses to create new ones, because new CAs would match neither the images in use nor the trust anchor in AWS.

If the management station host is lost:
1. Restore `/var/lib/iot-fleet` and `/etc/iot-fleet` from backup onto a new management station.
2. Run `mgt-station/install.sh` again. It also republishes `/etc/iot-fleet/public/`, so existing devices keep working with the restored station.

Without a backup, enrolled devices keep running and still accept Greengrass deployments, but nobody can open a shell on them, because the only SSH key they accept is gone. Getting that access back means re-enrolling every device.

> **To be written:** a tested backup procedure (what to copy, how often, how to encrypt it) and a restore drill.

## Troubleshooting

| Symptom | Check |
|---|---|
| `iotctl: … is not a member of iot-management` | `id` shows your groups. Log out and in after being added |
| `Host key verification failed` | The device was reset. Do not edit `known_hosts`; retire and re-enroll the device |
| A component's `Install` fails ("not installed") | Baseline drift: `iotctl device check <thing>`; bring the device back to the baseline in `edge/host-prep.sh` |
| A job stays QUEUED | The device is offline or `iot-jobs-agent` is not running: `iotctl health <thing>`, then `systemctl status iot-jobs-agent` in a tunnel session |
| `iotctl: refusing to run with stored AWS keys` | Remove the key files from `/var/lib/iot-fleet/.aws`. The management station uses its instance profile or Roles Anywhere |
| `WARNING: the … certificate expires in N days and automatic renewal has not happened` | The renewal timer has been failing. See [Certificates on the management station](#certificates-on-the-management-station) |
| AWS calls fail on an on-premises management station that worked before | Run `iotctl station certs`. If the Roles Anywhere client certificate has expired, run `iotctl station renew-certs` |
