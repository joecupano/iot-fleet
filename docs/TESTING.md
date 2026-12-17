# Testing

This document is for people who change the code in this repository. It covers the local checks, which need no AWS account, network or device, and the live acceptance sequence on real devices.

Every script the documentation invokes is committed executable (Git mode `100755`). Maintainers change modes with `git update-index --chmod=+x <file>`; `tests/test_layout.sh` checks every script the documents mention.

## Local checks

Run these on the workstation before changing anything:

```bash
tests/run.sh
```

This runs, without AWS, network or device:
- `bash -n` on every script, including the files embedded in `host-prep.sh`
- Python compile checks
- `git diff --check`
- these suites:

| Suite | Covers |
|---|---|
| `tests/test_host_prep.sh` | device baseline v6 (Ubuntu 24.04, Pi and NUC): the station named by IP only, no network package sources, update timers masked, no package installs on a running device, the `package-state` list and its sha; the jobs agent and staged nucleus lite upgrade units and when they run, platform recorded once, OS refused unless Ubuntu 24.04, purged packages and the apt pin, wired-only netplan, plain `resolv.conf`, USB/serial/Bluetooth access for components, the `iot-wifi` scan helper and its single sudoers line, image stage |
| `tests/test_image.sh` | image inputs and build on the workstation: the station's published public identity, base-image pins (signed `SHA256SUMS`, 24.04 file names), Greengrass pins per architecture (`Architecture` field), one bundle per platform carrying only its architecture, `workstation/image/build-image.sh` input checks and the in-root steps (baseline applied, identity and build state stripped) with a stand-in chroot, refusal on the management station, the image's dpkg status and `PACKAGES_SHA256` recorded; the HostUpdate nucleus zips (deterministic, one architecture each) |
| `tests/test_hostupdate.sh` | package change sets: `workstation/hostupdate.sh` states (add, list, retire), `plan` and `build` against a stand-in apt (every from-state must reach the same state, explicit removals, the baseline's `PACKAGES` and `PURGED` enforced, deterministic `changes-<arch>.zip`); `apply-host-update.sh` on the device (zip and deb hashes checked, a state not in `FROM` refused, apt's simulation must predict `TO`, both refused before any change; install, verify, baseline, nucleus staging, skip on re-run) |
| `tests/test_jobs_agent.py` | the device's `iot-jobs-agent` against fake MQTT messages: only `iotfleet-` jobs, unknown actions REJECTED, each job once, reboot completed across a boot ID change, rotation actions |
| `tests/check_doc_links.py` | every relative link in `README.md` and `docs/*.md` points at an existing file, and every `#anchor` at a heading in it, so renumbering or renaming a step can't leave a dead link |
| `tests/test_layout.sh` | repository layout: the device baseline copy in the HostUpdate component is identical to `edge/host-prep.sh`; no `mgt-station/` folder; `workstation/` runs with only `edge/` beside it; every script named in the README and docs exists and is executable |
| `tests/test_artifacts.sh` | self-contained component artifacts: `build-artifact.sh` lock (baseline and required packages left out) and build (programs checked for the right CPU, libraries by SONAME, reproducible zips, refusal on the station), the recipe architecture rule |
| `tests/test_tokencard.sh` | workstation token writers: format and target checks (Pi boot partition, NUC EFI partition, `IOT-TOKEN` stick), batch order, unswapped cards; the same locations as the first-boot agent |

## Live acceptance on real hardware (one Pi and one NUC)

Run this only when a sandbox management station (the `management-station` branch) and two test devices, a Pi and a NUC, are explicitly available. Record results without secrets: no tokens, keys or account IDs.

**Setup:** a management station reachable from the devices, built from the `management-station` branch, and a workstation set up as in [WORKSTATION-SETUP.md](WORKSTATION-SETUP.md).

| # | Action | Expected |
|---|---|---|
| 1 | `workstation/image.sh pin-base` and `pin-greengrass` with a deliberately wrong sha256 | Refused; nothing written to the lock files |
| 2 | Build both bundles and images (`workstation/image.sh bundle`, `workstation/image/build-image.sh`) | Manifest shows the pinned base image, the baseline SHA-256, the station key fingerprint and `PACKAGES_SHA256`; no private key in either bundle |
| 3 | Write the Pi image to a card and the NUC image to its disk; write tokens with `workstation/write-token.sh` (Pi boot partition, NUC EFI partition, `IOT-TOKEN` stick) | Each target is recognised; a wrong path is refused; the token id printed matches the station's `iotctl token list` |
| 4 | Boot both devices | Both appear in the station's enrollment queue with distinct host-key fingerprints |
| 5 | After approval, `packages_sha256` on each device equals its image's `PACKAGES_SHA256` | First boot changed no package |
| 6 | `hostupdate.sh states add` for both images; `build --snapshot <newer>` with a kernel upgrade, one `--add` and one `--remove`; deploy through a Base release | The simulation predicts the real result on both architectures; HostUpdate reports FINISHED; the device boots the new kernel after a reboot job |
| 7 | Deploy a change set that pins an older package version | The device returns to the earlier package state |
| 8 | Install a package by hand in a shell session, then deploy a change set | HostUpdate refuses it (state not covered) and changes nothing |

## Behavior that needs live validation

These are implemented to the documentation available, but only real hardware can prove them:

1. **Image build:** `workstation/image/build-image.sh` on a real workstation for both platforms:
   - `host-prep.sh apply --image` passes its final check in the chroot (arm64 under qemu-user-static); purging snapd and cloud-init inside the chroot leaves no seeded snaps or cloud-init state
   - installing `linux-generic` in the NUC cloud image's chroot updates GRUB, and the image boots on an N100 with UEFI (Secure Boot on and off)
   - the Pi image boots on a Pi 4 and a Pi 5; the root filesystem grows to the card on first boot
2. **Ubuntu 24.04 baseline, on a Pi and on a NUC:**
   - `ssh.service` (not `ssh.socket`) listens on localhost only, with the host key `iot-hostkey.service` made on first boot
   - `iot-growfs` grows the root filesystem once; WiFi stays unassociated (`iw dev` shows no link) and `sudo -u ggc_user sudo -n /usr/local/sbin/iot-wifi scan` lists access points
   - `ggc_user` can open a USB device (`plugdev`), a USB serial adapter (`dialout`) and BlueZ over D-Bus (`bluetooth`)
   - no network package sources (`ubuntu.sources` and `sources.list` empty, no apt lists), the Ubuntu update timers masked, and nothing on the device starts apt (`journalctl` over 24 hours)
   - a NUC's thing name stays the same after a reboot and after re-imaging; two NUCs with the same SMBIOS UUID get different names
   - first boot finds the token on the Pi boot partition, the NUC EFI partition and a USB stick labelled `IOT-TOKEN`, and the stick's copy is wiped
3. **Firewall:** the nftables ruleset loads early (`iot-firewall.service`), first boot works with the station named only by IP (no DNS exception), and `/etc/resolv.conf` stays a plain file naming only the station (systemd-resolved is masked).
4. **Change sets on the device:**
   - HostUpdate runs as root (`RequiresPrivilege`) from its Run step on nucleus lite and shows FINISHED; Greengrass runs it again at each start and it skips the work
   - the offline apt transaction from a change set (local debs only, `SourceList=/dev/null`, `--no-download`) on arm64 and amd64: the simulation predicts the real result, including a kernel upgrade, a removal and an added package
   - change-set size on a Pi: the download and the free space needed in the Greengrass artifact store and `/var/cache`
5. **Nucleus lite:**
   - package name and version format of the pinned `.deb` (`GREENGRASS_LITE_PACKAGE`); systemd target `greengrass-lite.target` and the user owning `/etc/greengrass`
   - installing a nucleus lite `.deb` over the running one from `iot-staged-upgrade`, and reinstalling the previous version with `--allow-downgrades` when the new one does not reconnect
   - the architecture nucleus lite reports on a NUC (`amd64` or `x86_64`), against the recipe's manifest architecture
