# Troubleshooting

Errors and fixes for [FIRST-TIME-SETUP.md](FIRST-TIME-SETUP.md). Steps are named as in that guide (Step P.N).

| Symptom | Check |
|---|---|
| An AWS setup script fails because the session expired | Your `aws login` session ended (at most 12 hours). Run `workstation/3_configure_credentials.sh` or `aws login --profile fleet`, then re-run the script |
| `too old for 'aws login'` | Run `workstation/1_install_aws-cli.sh` again: it updates the CLI to the latest version |
| `this is an AWS bootstrap step: run it on the administrator workstation` | You ran a `workstation/` AWS script on the management station. Run it on the workstation |
| `install.sh` warns that Roles Anywhere ARNs are not set | Expected on the first run with `CRED_MODE=rolesanywhere`. Continue with Step 3.5 |
| `iotctl: … is not a member of iot-management` | `id` shows your groups. Log out and in after being added |
| `iotctl: refusing to run with stored AWS keys` | Remove the key files from `/var/lib/iot-fleet/.aws`. The management station uses its instance profile or Roles Anywhere |
| Step 2.3: `--account <12-digit lab account id> is required` | Pass the lab account's ID: `workstation/2_create_folder-n-environment.sh --account <id>`. An existing `workstation/env.sh` is kept; add `--force` to rewrite it |
| `signed in to account …, not the lab account …` | The `fleet` profile signs in to another account. `aws logout --profile fleet`, then re-run `workstation/3_configure_credentials.sh` and sign in as the lab's IAM user |
| `signed in as the root user` | Step 2.4 refuses the root user. `aws logout --profile fleet`, then sign in as the IAM user from Step 2.1 |
| `teardown-aws.sh` leaves a thing or certificate behind | Detaching is asynchronous. Wait a minute and run it again |
