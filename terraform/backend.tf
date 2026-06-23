# ---------------------------------------------------------------------------
# Remote state backend.
#
# Instead of keeping terraform.tfstate as a file on whoever-ran-it-last's
# laptop, we store it in the S3 bucket that the bootstrap config created, and
# use the DynamoDB table for locking. This is what lets more than one person
# (or a CI pipeline) work on the same infrastructure without corrupting state.
#
# The block is intentionally left mostly empty. Backend blocks can't use
# variables or interpolation, and our bucket name has the AWS account ID baked
# into it, so we can't hardcode it here and stay portable. The actual values
# get supplied at init time from backend.hcl:
#
#     terraform init -backend-config=backend.hcl
#
# See backend.hcl.example for what that file should contain.
# ---------------------------------------------------------------------------

terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  backend "s3" {
    key     = "nba-scraper/terraform.tfstate"
    encrypt = true
    # bucket, region, and dynamodb_table come from backend.hcl
  }
}
