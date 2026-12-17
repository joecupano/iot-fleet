# Troubleshooting

Errors and fixes for [FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md). Steps are named as in that guide (Step P.N).

| Symptom | Check |
|---|---|
| `Token has expired` from an AWS setup script | Your Identity Center session ended. Run `aws sso login --profile fleet`, then re-run the script |
| `this is an AWS bootstrap step: run it on the administrator workstation` | You ran a `1_…sh`–`8_…sh` script on the management station. Run it on the workstation |
| `install.sh` warns that Roles Anywhere ARNs are not set | Expected on the first run with `CRED_MODE=rolesanywhere`. Continue with Step 4.5 |
| `iotctl: … is not a member of iot-management` | `id` shows your groups. Log out and in after being added |
| `iotctl: refusing to run with stored AWS keys` | Remove the key files from `/var/lib/iot-fleet/.aws`. The management station uses its instance profile or Roles Anywhere |
| Step 3.3: `the profile is signed in to … not the fleet account` | The `fleet` profile signs in to another account. Delete the `fleet` profile from `~/.aws/config`, re-run `workstation/3_configure_credentials.sh` and choose the fleet account with `IoTFleetIoTAdministrator` |
| Step 3.3: `FAIL` lines | The console setup differs from the repository. Send the output to the AWS account administrator, who pastes the named file from `workstation/build/policies/` again (`workstation/lib/policy.sh render` regenerates them). Re-run until it passes |
| Step 3.3: `AccessDenied` on a read | The profile isn't `IoTFleetIoTAdministrator`, or the account administrator hasn't assigned it to `IoTFleetIoTAdmins` on the fleet account (Steps 2.9 and 2.10) |
| Step 2.7: `--account <12-digit fleet account id> is required` | Pass the fleet account's ID: `workstation/2_create_folder-n-environment.sh --account <id>`. An existing `workstation/env.sh` is kept; add `--force` to rewrite it |
| No alert emails arrive | Confirm the subscription email for each region and account (SNS sends one per topic), and check the topic's access policy is the rendered `alert-topic-…json`. `workstation/4_verify_console-setup.sh` checks the fleet account's rules, topics and subscriptions; the management account's are checked in the console. To test, sign in to the access portal as `AdministratorAccess` |
| An administrator's deployment, certificate or tunnel call fails with an explicit deny from a service control policy | Expected: `IoTFleetGuardrails` lets only the management station do these. Use `iotctl` |
