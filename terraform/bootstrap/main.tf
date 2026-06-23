# ---------------------------------------------------------------------------
# Bootstrap: creates the place where the *real* Terraform state lives.
#
# There's a chicken-and-egg problem with remote state. The main config wants
# to store its state in an S3 bucket, but Terraform can't create that bucket
# and use it as a backend in the same run -- the bucket has to exist first.
#
# So this little config runs on its own, with plain local state, and its only
# job is to stand up the S3 bucket (state storage) and a DynamoDB table
# (state locking). You run it once, by hand, and basically never touch it
# again. Its own state file is tiny and can just live in this folder.
# ---------------------------------------------------------------------------

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.region
}

variable "region" {
  default = "us-east-1"
}

# Bucket names are globally unique across all of AWS, so we can't just call
# it "nba-scraper-tfstate" and hope. Tacking the account ID on the end makes
# it unique to you without needing to invent something random.
data "aws_caller_identity" "current" {}

locals {
  state_bucket_name = "nba-scraper-tfstate-${data.aws_caller_identity.current.account_id}"
  lock_table_name   = "nba-scraper-tflock"
}

resource "aws_s3_bucket" "state" {
  bucket = local.state_bucket_name

  # State files are precious -- losing one means Terraform forgets what it
  # built. force_destroy stays false so you can't accidentally wipe the
  # bucket (and your history) with a careless destroy.
  force_destroy = false
}

# Keep every version of the state file. If a bad apply corrupts the state you
# can roll back to the previous version instead of rebuilding from scratch.
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

# State can hold secrets (DB passwords show up in resource attributes), so
# encrypt it at rest. SSE-S3 is enough here and costs nothing extra.
resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# No reason for a state bucket to ever be public. Slam every public-access
# door shut.
resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# The lock table stops two people (or two CI runs) from applying at the same
# time and trampling each other's state. Terraform grabs a row here before it
# writes, and releases it when it's done. PAY_PER_REQUEST means you only pay
# for the handful of reads/writes an apply actually does.
resource "aws_dynamodb_table" "lock" {
  name         = local.lock_table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }
}

# Print these out so you can paste them straight into the backend config.
output "state_bucket" {
  value = aws_s3_bucket.state.id
}

output "lock_table" {
  value = aws_dynamodb_table.lock.name
}
