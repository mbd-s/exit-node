# Monitoring with CloudWatch

The OpenTofu code in `infra/` sets up CloudWatch alarms in your AWS account that email you when a Pi stops reporting or reports a problem. Every 5 minutes, each Pi's watch timer sends a `Status` metric to CloudWatch:

| Value | Meaning |
|---|---|
| 0 | Healthy: connected to the tailnet |
| 1 | Tailnet offline, internet up |
| 2 | Tailscale needs a login (machine removed or key expired) |

Each card has two alarms, which email through SNS when they fire and again when they clear:

- `exitnode-<host>-missing`: no status for 20 minutes. The Pi is off, the site has no internet, or the Pi can't reach AWS.
- `exitnode-<host>-unhealthy`: a status above 0 for 10 minutes. The email shows the value.

There's also a dashboard named `exitnode`, and an IAM user, `exitnode-pi`, that can only call `cloudwatch:PutMetricData` in the `ExitNode` namespace. Everything fits in the AWS free tier.

The monitoring runs in your own AWS account rather than a hosted uptime service, so the install site's IP address and uptime stay in an account you control. The trade-off is that alerts carry status codes instead of text, and arrive only by email or SMS.

Each card keeps a long-lived access key for that IAM user, in a file only root can read. Someone with the key could send false status, or create new metrics in the namespace, each billed monthly. Short-lived credentials through IAM Roles Anywhere would still leave a private key on the card, because the Pi 5 has no TPM, and would add certificates that expire on a machine that's potentially hard to reach. The same card already holds the Tailscale node key, which is worth more to an attacker.

The spare's alarms have their actions turned off (`alerts_enabled = false`), so the spare doesn't email while it's stored.

## Stacks

- `infra/bootstrap`: the two roles GitHub Actions uses (trusting the account's existing GitHub OIDC provider), and the Pis' IAM user. You plan and apply it by hand, so CI can never change its own permissions.
- `infra/monitoring`: the SNS topic, alarms, and dashboard. Pull requests that touch it get a plan in the workflow summary, and a merge to `main` applies it (`.github/workflows/opentofu.yml`). The plan role is read-only and only pull requests can assume it; the apply role can only manage these resources and only `main` can assume it.

The CI roles list named actions rather than wildcards. If a change fails with AccessDenied, add the action the error names in `infra/bootstrap/main.tf`.

## First setup

The commands below assume an AWS CLI profile for the account. They use `exitnode` as the profile name:

```
export AWS_PROFILE=exitnode
```

The account needs two things this project doesn't create, because other projects in the same account share them: an S3 bucket for OpenTofu state (versioned, ideally), and the GitHub Actions OIDC identity provider for `token.actions.githubusercontent.com` with audience `sts.amazonaws.com`. Manage both in the account's own base configuration. This project's state goes under the `exitnode/` prefix in the bucket.

1. Check that both exist:

```
aws s3api get-bucket-versioning --bucket <state bucket>
```

```
aws iam get-open-id-connect-provider --open-id-connect-provider-arn \
    arn:aws:iam::<account id>:oidc-provider/token.actions.githubusercontent.com
```

The provider's `ClientIDList` must include `sts.amazonaws.com`.

2. Copy `infra/backend.hcl.example` to `infra/backend.hcl`, and each stack's `terraform.tfvars.example` to `terraform.tfvars`, and fill them in. All three files are git-ignored. For `github_subject_prefix`, use the subject prefix GitHub puts in the repository's OIDC tokens:

```
gh api repos/<owner>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix
```

3. Apply the bootstrap stack:

```
tofu -chdir=infra/bootstrap init -backend-config=../backend.hcl
```

```
tofu -chdir=infra/bootstrap plan -out=tfplan
```

```
tofu -chdir=infra/bootstrap apply tfplan
```

4. Give the repo what the workflow needs:

The workflow uses `AWS_REGION` for both the resources and the state bucket, so set it to the bucket's region. Until the role variables are set, the workflow skips its plan and apply jobs.

```
gh variable set AWS_REGION --body <region>
```

```
gh variable set TF_STATE_BUCKET --body <state bucket>
```

```
gh variable set AWS_PLAN_ROLE_ARN --body "$(tofu -chdir=infra/bootstrap output -raw plan_role_arn)"
```

```
gh variable set AWS_APPLY_ROLE_ARN --body "$(tofu -chdir=infra/bootstrap output -raw apply_role_arn)"
```

```
gh secret set ALERT_EMAIL
```

   The last one prompts for the alert email address.

5. Run the OpenTofu workflow on `main` once to create the monitoring resources:

```
gh workflow run opentofu.yml --ref main
```

6. Click the confirmation link in the email from AWS Notifications.
7. Create one access key per card, straight into an item in your 1Password `Private` vault, so the secret is never printed, written to a file, or passed on a command line. For the main card:

```
bin/create-access-key exitnode-aws
```

   Run it again with `exitnode-spare-aws` for the spare. The script refuses if the item already exists, and deletes the new key if 1Password can't store it. The keys are created outside OpenTofu so the secrets never end up in the state file.

   In `secrets/exitnode.env`, reference the item's fields:

```
AWS_ACCESS_KEY_ID='{{ op://Private/exitnode-aws/AWS_ACCESS_KEY_ID }}'
AWS_SECRET_ACCESS_KEY='{{ op://Private/exitnode-aws/AWS_SECRET_ACCESS_KEY }}'
```

   `secrets/exitnode-spare.env` references `exitnode-spare-aws` the same way.

8. Provision (or re-run provisioning on) each card with its settings file ([IMAGING.md](IMAGING.md), step 5).

## Checking it works

On the Pi, run the watch timer once instead of waiting 5 minutes:

```
sudo systemctl start exitnode-watch
```

```
journalctl -u exitnode-watch -n 5 --no-pager
```

No "could not send status" line means CloudWatch accepted it. On your computer, the metric shows up within a few minutes:

```
aws cloudwatch list-metrics --namespace ExitNode
```

The dashboard URL is an output of the monitoring stack:

```
tofu -chdir=infra/monitoring output dashboard_url
```

## After a card swap

Turn the alerts on for the card that's now running and off for the stored one, in `infra/monitoring/hosts.auto.tfvars`:

```
hosts = {
  "exit-node"       = { alerts_enabled = false }
  "exit-node-spare" = { alerts_enabled = true }
}
```

Open a pull request with the change, check the plan in the workflow summary, and merge it. The merge applies it.

## Revoking a card's key

If a card is lost, list the keys and delete that card's:

```
aws iam list-access-keys --user-name exitnode-pi
```

```
aws iam delete-access-key --user-name exitnode-pi --access-key-id <key id>
```

Then delete that card's 1Password item (`exitnode-aws` for the main card, `exitnode-spare-aws` for the spare), so a replacement key can take the same name:

```
op item delete <item> --vault Private
```
