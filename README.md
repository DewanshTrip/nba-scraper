# NBA Scraper — Dockerized, Postgres-backed, AWS Fargate

Scrapes per-game scoring leaderboards from stats.nba.com across a range of
seasons and writes them to Postgres. Runs locally with docker compose, and
deploys to AWS as a scheduled ECS Fargate task writing to RDS.

## Layout

```
app/            scraper + db writer + entrypoint
  scraper.py    fetches league-leader data -> DataFrame
  db.py         writes DataFrame to Postgres (SQLAlchemy)
  main.py       entrypoint, all config via env vars
Dockerfile
docker-compose.yml   local Postgres + scraper
terraform/      VPC, RDS, ECR, ECS Fargate, EventBridge schedule
  backend.tf         remote-state backend (S3 + DynamoDB locking)
  backend.hcl.example  copy to backend.hcl, fill in your bucket
  bootstrap/         one-time setup that creates the state bucket + lock table
```

## Run locally

```bash
docker compose up --build
```

This starts Postgres, waits for it to be healthy, then runs the scraper
(defaults to seasons 2018-19 and 2019-20 with short delays). Data lands in
the `player_leaders` table. Inspect it:

```bash
docker compose exec db psql -U nba -d nba -c "select count(*) from player_leaders;"
```

## Configuration (env vars)

| Var            | Default | Meaning                                   |
|----------------|---------|-------------------------------------------|
| `DATABASE_URL` | —       | required, `postgresql+psycopg2://...`     |
| `START_YEAR`   | 2010    | first season start year                   |
| `END_YEAR`     | 2019    | last season start year                    |
| `MIN_DELAY`    | 5       | min seconds between requests              |
| `MAX_DELAY`    | 40      | max seconds between requests              |
| `LOG_LEVEL`    | INFO    | logging level                             |

## Deploy to AWS

Prereqs: AWS CLI configured, Docker, Terraform >= 1.5.

### 0. One-time: create the remote-state backend

Terraform's own state needs somewhere to live before the main config can
use it. The `bootstrap/` config creates that home — an S3 bucket for the
state file and a DynamoDB table for locking — and keeps its own (tiny) state
locally. You run this once per AWS account and basically forget about it.

```bash
cd terraform/bootstrap
terraform init
terraform apply
terraform output      # note the state_bucket and lock_table names
```

Then point the main config at that backend:

```bash
cd ..
cp backend.hcl.example backend.hcl
# edit backend.hcl: paste in the bucket name from the bootstrap output
#   (it has your AWS account ID in it)
```

### 1. Provision the infrastructure

```bash
export TF_VAR_db_password='choose-a-strong-password'
terraform init -backend-config=backend.hcl
terraform apply
```

The `-backend-config=backend.hcl` flag is what wires Terraform up to the S3
bucket. After this, state lives in S3 and every apply takes a lock so two
people can't stomp on each other. Note the `ecr_repository_url` output.

### 2. Build and push the image

```bash
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=us-east-1
REPO=$(terraform output -raw ecr_repository_url)

aws ecr get-login-password --region $REGION \
  | docker login --username AWS --password-stdin "$ACCOUNT.dkr.ecr.$REGION.amazonaws.com"

docker build -t "$REPO:latest" ..
docker push "$REPO:latest"
```

### 3. Let it run

The EventBridge rule runs the task on `schedule_expression` (default: weekly,
Mondays 06:00 UTC). To trigger a run immediately instead of waiting, use the
`manual_run_command` from `terraform output`.

Logs stream to CloudWatch under `/ecs/nba-scraper`.

## CI/CD (GitHub Actions)

Two workflows live in `.github/workflows/`:

- **terraform-check.yml** runs on pull requests touching `terraform/`. It
  checks formatting and validates the config. It never touches AWS or real
  state, so it needs no credentials.
- **terraform-plan.yml** also runs on those PRs. It runs `terraform plan`
  against the real state and posts the diff as a PR comment (updated in place
  on each push), so a reviewer sees exactly what would change before
  approving. It uses a separate **read-only** OIDC role — it can look at
  everything and change nothing.
- **deploy.yml** runs on merges to `main` that touch the app or Dockerfile.
  It builds the image and pushes it to ECR, tagged with both the commit SHA
  and `latest`.

The deploy and plan workflows authenticate to AWS with **OIDC** — no access
keys are stored anywhere. Two distinct roles are set up by
`terraform/github_oidc.tf`: a push-capable one trusted only for `main`, and a
read-only one trusted only for pull requests. Wire them to your repo:

1. Set the repo in Terraform and apply:

   ```bash
   export TF_VAR_github_repo='DewanshTrip/nba-scraper'   # your owner/repo
   terraform apply
   ```

2. Take the `github_deploy_role_arn` output and, in the GitHub repo under
   **Settings → Secrets and variables → Actions → Variables**, add two
   repository *variables* (not secrets):

   | Name                  | Value                                  |
   |-----------------------|----------------------------------------|
   | `AWS_DEPLOY_ROLE_ARN` | the `github_deploy_role_arn` output    |
   | `AWS_PLAN_ROLE_ARN`   | the `github_plan_role_arn` output      |
   | `AWS_REGION`          | `us-east-1`                            |

That's it — push to `main` and the image builds and ships on its own. The ECS
task picks up the new `latest` on its next scheduled run.

## Cost notes

- **RDS** `db.t3.micro` + 20GB sits inside the AWS free tier for 12 months.
- **Fargate** is billed per-second only while a task runs (a few minutes per
  scrape), so idle cost is ~zero.
- No NAT gateway: the task runs in a public subnet with a public IP, saving
  ~$32/mo. RDS stays private and is only reachable from the task's security
  group.

## Notes

- `run_inserted_at` is stamped on every row, so repeated runs append history
  rather than overwriting. Switch `if_exists="append"` to `"replace"` in
  `db.py` if you'd rather keep only the latest snapshot.
- The browser-like headers in `scraper.py` are required; stats.nba.com
  returns 403 to default request libraries.
