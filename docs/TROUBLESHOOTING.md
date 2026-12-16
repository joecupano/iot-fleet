# Troubleshooting

Errors and fixes for [FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md) and [ONBOARDING.md](ONBOARDING.md). Steps are named as in that guide (Step P.N).

| Symptom | Check |
|---|---|
| `Token has expired` from an AWS setup script | Your Identity Center session ended. Run `aws sso login --profile fleet`, then re-run the script |
| `this is an AWS bootstrap step: run it on the administrator machine` | You ran a `3_…sh`–`9_…sh` script on the management station. Run it on the administrator machine |
| `install.sh` warns that Roles Anywhere ARNs are not set | Expected on the first run with `CRED_MODE=rolesanywhere`. Continue with Step 3.5 |
| `iotctl: … is not a member of iot-management` | `id` shows your groups. Log out and in after being added |
| `iotctl: refusing to run with stored AWS keys` | Remove the key files from `/var/lib/iot-fleet/.aws`. The management station uses its instance profile or Roles Anywhere |
| Step 2.1 or 2.7: `is the Organization's management account` | The `fleet` profile signs in to the management account. Point the `fleet` profile at the fleet account (`aws sso login --profile fleet`), then re-run `aws/3_create_folder-n-environment.sh` (Step 2.1). `aws/env.sh` looks the account up each time it's sourced, so it needn't be regenerated |
| Step 2.1 or 2.7: `is not in an AWS Organization` | Create the Organization and the fleet member account first ([Part 1](FIRST-TIME-SETUP.md#part-1-aws-console-setup-by-hand)) |
| `aws/setup-org.sh`: `Identity Center group(s) missing` | Create the groups with exactly those names in the IAM Identity Center console ([Step 1.5](FIRST-TIME-SETUP.md#step-15-create-the-groups)), then re-run |
| `aws/setup-org.sh`: `cannot use the fleet-org profile` or `not the management account` | Point the `fleet-org` profile at the management account with `IoTFleetOrgAdministrator` and run `aws sso login --profile fleet-org` |
| `aws/setup-org.sh`: `cannot tell the IAM Identity Center region` | Run it as `IDC_REGION=<region> aws/setup-org.sh --alert-email <address>` |
| No alert emails arrive | Confirm the subscription email for each region and account (SNS sends one per topic). Re-running `aws/setup-org.sh` should produce an Identity Center alert to test with |
| An administrator's deployment, certificate or tunnel call fails with an explicit deny from a service control policy | Expected: `IoTFleetGuardrails` lets only the management station do these. Use `iotctl` |
