# AWS ingest (Lambda + S3 + EventBridge Scheduler)

Learning exercise: run the `ingest` step on a schedule in AWS instead of the local
`while true; sleep 60` loop. Scope is deliberately just the ingest step (fetch
citybik.es -> land raw JSON in S3) - no dbt/load/orchestration here, and nothing
under the main project's `src/` was touched to build this.

## Why it's a separate, self-contained codebase

`lambda/lambda_handler.py` duplicates the small fetch/validate/key-building logic
from `src/ingest.py` + `src/storage.py` instead of importing them. Those modules
are wired to a `Settings` class with required, disk-oriented fields
(`pending_raw_data_dir`, `duckdb_path`, ...) that have nothing to do with Lambda -
reusing them would mean setting irrelevant env vars in the Lambda console just to
satisfy pydantic's fail-fast validation. This is a deliberate, scoped duplication
(see the module docstring), not DRY drift: the two paths share the same source
contract (citybik.es's response shape) but no shared infrastructure worth coupling.

## What exists here

```
infra/aws/
  terraform/           # IaC - local tfstate on disk (gitignored), no remote backend
    provider.tf         #   (deliberate for a solo project - see trade-offs below)
    variables.tf
    main.tf
    outputs.tf
    terraform.tfvars.example  #   copy to terraform.tfvars (gitignored) - databricks_external_id
  lambda/
    lambda_handler.py   # the Lambda's own code (self-contained, see above)
    requirements.txt    # requests + pydantic + pydantic-settings (boto3 excluded -
                         # it's preinstalled in the Lambda Python runtime)
  package.sh            # builds build/ingest_lambda.zip that Terraform deploys
  build/                # gitignored - zip + the installed deps dir
```

## How it was built (2026-11-07)

1. `./package.sh` - `uv pip install --target build/package -r lambda/requirements.txt`,
   then zips `build/package/` + `lambda_handler.py` flat into
   `build/ingest_lambda.zip` ("jeden zip" packaging: code + deps together, no Layer).
   Used `uv pip install` and Python's stdlib `zipfile` because neither a bare `pip`
   nor a `zip` binary exists in this shell - `uv` and `python3 -m zipfile` do the
   same job without new system dependencies.
2. `terraform init && terraform plan -out=tfplan && terraform apply tfplan` from
   `terraform/`.
3. Manual smoke test: `aws lambda invoke --function-name nextbike-duckdb-ingest
   --payload '{}' out.json`, then `aws s3 ls s3://<bucket>/ --recursive` to confirm
   the object actually landed - mirrors the "Pierwszy test" step from the original
   plan, done via CLI instead of the Lambda console's "Test" button.
4. Confirmed the EventBridge Scheduler itself (not just the manual invoke) is
   firing the Lambda every minute by watching the bucket for a second object to
   appear on its own.

### A real "don't trust claims without verification" moment

The first `terraform plan` failed: the AWS provider's own schema (v5.100.0, the
version pinned by `~> 5.0`) didn't recognize `"python3.14"` as a valid
`aws_lambda_function.runtime` value, even though AWS Lambda has supported it since
Nov 2025 and the local interpreter here is 3.14.4. The Terraform *provider*
(a separate piece of software from the AWS API) hadn't caught up yet in the
version we'd pinned. Fixed by bumping the version constraint to `~> 6.0` (resolved
to 6.72.0), which does know about it. This mattered concretely: the deployment
package's compiled extension (`pydantic_core`) was built as a
`cpython-314-x86_64-linux-gnu.so` - it would not have loaded on a `python3.13`
runtime, so silently falling back to 3.13 instead of fixing the provider version
would have produced a working `terraform apply` and a Lambda that crashes on
every invoke with an `ImportError`.

## What's actually running in AWS (eu-central-1, account 915238109570)

| Resource | Name |
|---|---|
| S3 bucket (landing zone) | `nextbike-duckdb-raw-915238109570` |
| Lambda function | `nextbike-duckdb-ingest` |
| Lambda execution role | `nextbike-duckdb-ingest-lambda-exec` |
| EventBridge Scheduler rule | `nextbike-duckdb-ingest-every-minute` (rate(1 minute)) |
| Scheduler's invoke role | `nextbike-duckdb-ingest-scheduler-invoke` |
| CloudWatch log group | `/aws/lambda/nextbike-duckdb-ingest` (retention: 14 days) |

IAM is least-privilege throughout: the Lambda's role can only `s3:PutObject` into
this one bucket's objects (not `Resource: "*"`), and the Scheduler's role can only
`lambda:InvokeFunction` on this one function - nothing else in the account.

## Usage

```bash
./package.sh                           # rebuild the zip after any handler change
cd terraform
terraform plan -out=tfplan
terraform apply tfplan

# manual test
aws lambda invoke --function-name nextbike-duckdb-ingest --payload '{}' /dev/stdout
aws s3 ls s3://$(terraform output -raw raw_bucket_name)/ --recursive | tail

# tear down everything (bucket, roles, function, schedule)
terraform destroy
```

## Explicitly out of scope this round (see main CLAUDE.md "świadomy zakres")

- **Billing alert/budget** - skipped on request this round. Cost at 1 req/min is
  roughly $0.3-0.5/month (S3 PUT requests + growing storage; EventBridge
  Scheduler itself is free under 14M invocations/month) - see chat for the
  breakdown. Add a budget before leaving this running unattended for a long time;
  the only thing that grows unboundedly here is S3 storage, since nothing
  currently expires old objects.
- **Remote Terraform state/locking** - local `terraform.tfstate` on disk
  (gitignored - it contains real ARNs/account data, never commit it). Only
  worth the S3-backend complexity once a second person or CI applies against
  the same state.
- **A Lambda-side loader into DuckDB** - this only lands files in S3, the same
  role as the local pipeline's `data/raw/pending/` landing zone. Nothing
  downstream reads them yet; that's the same pending/processed-boundary problem
  the local pipeline already has, just with S3 keys instead of local paths.
- **Object lifecycle/expiration on the bucket** - only `AbortIncompleteMultipartUpload`
  is configured. A real retention rule (e.g. transition to Glacier or expire after
  N days) is a TODO once there's an actual downstream consumer deciding what "safe
  to delete" means.

## Local vs AWS - what doesn't carry over 1:1

- **Polling cadence**: locally it's *inside* the process (`while true; sleep 60`
  wrapping `main.py ingest`). In AWS it's *external* - EventBridge Scheduler
  decides when the Lambda runs; the handler itself has no notion of `sleep` or
  `REQUEST_DELAY_SECONDS`. A process built around an internal sleep-loop doesn't
  port 1:1 to serverless - the orchestrator takes over that responsibility.
- **Storage target**: Lambda's `/tmp` is ephemeral (wiped between invocations,
  not shared across concurrent ones) - there is no local disk to land files on,
  which is the whole reason this needs S3 instead of `data/raw/pending/`.
- **Error handling**: the local CLI path logs and lets exceptions propagate to
  the orchestrator's exit code. The Lambda handler does the same but for a
  different reason - an uncaught exception here is what makes the invocation
  show up in CloudWatch's `Errors` metric; swallowing it with `try/except` would
  hide failures from the one dashboard that's supposed to catch them.
