# ---------------------------------------------------------------------------
# Lets GitHub Actions authenticate to AWS without any stored secrets.
#
# The old way of doing this was to mint an IAM user, generate an access key,
# and paste it into GitHub's secrets. That key then sits there forever as a
# liability. OIDC avoids all of that: GitHub hands AWS a short-lived signed
# token proving "this is workflow X running on repo Y", AWS trusts it because
# of the provider below, and the run gets temporary credentials that expire on
# their own. Nothing long-lived to leak or rotate.
# ---------------------------------------------------------------------------

variable "github_repo" {
  description = "owner/repo that's allowed to assume the deploy role, e.g. DewanshTrip/nba-scraper"
  type        = string
}

# Used below to build the lock table's ARN. The main config didn't need the
# account ID until now, so the data source lives here next to its first use.
data "aws_caller_identity" "current" {}

# Registers GitHub's token issuer with AWS as a trusted identity provider.
# The thumbprint is GitHub's well-known root CA fingerprint.
resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

# The trust policy is the important bit. It says: only tokens from GitHub's
# issuer, only when the audience is sts.amazonaws.com, and only from the main
# branch of our specific repo, may assume this role. The "sub" condition is
# what stops some other repo (or a random PR branch) from grabbing it.
data "aws_iam_policy_document" "github_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "github_deploy" {
  name               = "${var.project}-github-deploy"
  assume_role_policy = data.aws_iam_policy_document.github_assume.json
}

# What the workflow is actually allowed to do once it's in: log in to ECR and
# push an image. Nothing more -- it can't touch RDS, read secrets, or change
# infrastructure. The ecr:GetAuthorizationToken call needs "*" because it
# isn't scoped to a single repository; the push actions are locked to our repo.
data "aws_iam_policy_document" "github_deploy" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "EcrPush"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:CompleteLayerUpload",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
      "ecr:BatchGetImage",
    ]
    resources = [aws_ecr_repository.repo.arn]
  }
}

resource "aws_iam_role_policy" "github_deploy" {
  name   = "ecr-push"
  role   = aws_iam_role.github_deploy.id
  policy = data.aws_iam_policy_document.github_deploy.json
}

output "github_deploy_role_arn" {
  description = "Set this as the AWS_DEPLOY_ROLE_ARN variable in the GitHub repo"
  value       = aws_iam_role.github_deploy.arn
}

# ---------------------------------------------------------------------------
# A second, separate role for the PR plan workflow.
#
# Why a whole separate role instead of reusing the deploy one? Two reasons.
# First, trust: a plan runs on the pull_request event, whose OIDC token has a
# "sub" of repo:owner/repo:pull_request -- not the refs/heads/main that the
# deploy role demands -- so it wouldn't be allowed to assume that role anyway.
# Second, blast radius: a plan only ever needs to *read*. Giving the PR
# workflow (which runs code from branches, including forks if you ever allow
# them) nothing but read access means a malicious or buggy PR can't change a
# single thing in AWS. Keeping the two roles apart is the whole point.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "github_plan_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Pull-request tokens carry this sub, regardless of which branch the PR
    # comes from, so this is what scopes the role to "PRs on this repo".
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:pull_request"]
    }
  }
}

resource "aws_iam_role" "github_plan" {
  name               = "${var.project}-github-plan"
  assume_role_policy = data.aws_iam_policy_document.github_plan_assume.json
}

# ReadOnlyAccess is an AWS-managed policy covering Describe/Get/List across
# services. terraform plan only needs to read current resource state to work
# out the diff, so read-only is exactly the right ceiling -- the plan can see
# everything it needs and change nothing.
resource "aws_iam_role_policy_attachment" "github_plan_readonly" {
  role       = aws_iam_role.github_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# The plan also reads remote state from S3 and takes a lock in DynamoDB, which
# ReadOnlyAccess already permits for the read side. But a plan needs to *write*
# a lock item to DynamoDB and release it, so grant just those two actions on
# just the lock table. Without this, plan would fail trying to acquire the
# state lock.
data "aws_iam_policy_document" "github_plan_lock" {
  statement {
    sid = "StateLock"
    actions = [
      "dynamodb:PutItem",
      "dynamodb:DeleteItem",
    ]
    # The lock table is created by the bootstrap config, so reference it by the
    # name we know it has rather than by a resource attribute that lives in a
    # different state file.
    resources = ["arn:aws:dynamodb:${var.region}:${data.aws_caller_identity.current.account_id}:table/nba-scraper-tflock"]
  }
}

resource "aws_iam_role_policy" "github_plan_lock" {
  name   = "state-lock"
  role   = aws_iam_role.github_plan.id
  policy = data.aws_iam_policy_document.github_plan_lock.json
}

output "github_plan_role_arn" {
  description = "Set this as the AWS_PLAN_ROLE_ARN variable in the GitHub repo"
  value       = aws_iam_role.github_plan.arn
}
