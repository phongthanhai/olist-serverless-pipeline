# Infrastructure

Two Terraform stacks. Both need Terraform 1.11 or newer (`terraform version`).

| Stack | What | State |
| --- | --- | --- |
| `terraform/bootstrap` | the S3 bucket that holds remote state | local file, gitignored |
| `terraform/foundation` | buckets, IAM roles, Glue databases, Athena workgroup | S3, locked with `use_lockfile` |

## The account I run this in

A shared sandbox account, so the code follows its rules:

- Only `us-east-1` is allowed. Both stacks default to it.
- I can only use S3 buckets named `<my username>-*`, so every name starts with `name_prefix` (my IAM username, set in `terraform.tfvars`, never committed). Glue databases, roles and the workgroup get the same prefix so they can't collide with other users: `<username>_olist_bronze`, `<username>-olist-glue-job`.
- No billing access, so there's no AWS Budget. Cost guards are the Athena scan cap now, and small Glue jobs later.
- MFA is required. Sign in with `aws configure set region us-east-1 && aws login`. verify: if Terraform doesn't pick up those credentials, run `eval "$(aws configure export-credentials --format env)"` in the same shell first.

## First time

```bash
# 0. sign in (once per session)
aws login
aws sts get-caller-identity          # should show my user

# 1. state bucket
cd infra/terraform/bootstrap
cp terraform.tfvars.example terraform.tfvars    # put my username in name_prefix
terraform init
terraform apply
terraform output -raw backend_hcl > ../foundation/backend.hcl

# 2. foundation
cd ../foundation
cp terraform.tfvars.example terraform.tfvars    # same username
terraform init -backend-config=backend.hcl
terraform test                                  # offline, mocked provider
terraform plan -out=tfplan
terraform apply tfplan

# 3. Day 5 check: Athena queries an empty Iceberg table
cd ../../..
./infra/scripts/athena_smoke_test.sh
```

## Never commit

`*.tfstate`, `terraform.tfvars`, `backend.hcl`, `tfplan`, `.terraform/`. `.gitignore` covers them and `tests/infra` checks it. Do commit `.terraform.lock.hcl`.

## Tearing down

The raw bucket denies deletes to everyone. Remove the `DenyRawDeletes` statement in `foundation/s3.tf` and apply, then empty the buckets (objects *and* versions) and run `terraform destroy`. The state bucket has `prevent_destroy`: remove it, then destroy the bootstrap stack last.
