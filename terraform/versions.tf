terraform {
  required_version = ">= 1.10.0" # 1.10+ supports native S3 state locking (use_lockfile)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }

  # Remote state in S3. The bucket/key/region differ per environment and are
  # passed at init time:  terraform init -backend-config=envs/staging.backend.hcl
  backend "s3" {}
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
