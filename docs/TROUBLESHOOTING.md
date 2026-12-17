# Troubleshooting

Errors and fixes for [WORKSTATION-SETUP.md](WORKSTATION-SETUP.md) and [DEVICE-SETUP.md](DEVICE-SETUP.md). AWS and management station errors are in the `management-station` branch's documentation.

| Symptom | Check |
|---|---|
| `Token has expired` | Your Identity Center session ended. Run `aws sso login --profile fleet`, then re-run the command |
| `this is a workstation step` | You ran an image, change-set or token script on the management station. Run it on the workstation |
| `bundle` refused: `host-prep.sh` differs from the station's | Workstation and station are on different commits. Update the older clone ([ADD-WORKSTATION.md](ADD-WORKSTATION.md#5-use-the-same-code-as-the-station)) |
| `bundle` asks for a password or repeats the key passphrase | Your key isn't installed on the station: run `ssh-copy-id` again, or `ssh-add` first |
| `pin-base` or `pin-greengrass` reports a sha256 mismatch | The URL's file is not the one the checksum was published for. Re-check both against the release page; nothing is written until they match |
| `iotctl: … is not a member of iot-management` | `id` shows your groups. Log out and in after being added |
