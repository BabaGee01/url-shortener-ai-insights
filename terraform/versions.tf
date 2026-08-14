terraform {
  required_version = ">= 1.7.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
  }
}

# Primary region: everything except the Bedrock call itself lives here.
# Keep this eu-west-2 (London) to match the article's "your request stays
# inside EU regions" story — the Bedrock model call goes out via an EU
# cross-region inference profile, not a second provider block.
provider "aws" {
  region = var.aws_region
}
