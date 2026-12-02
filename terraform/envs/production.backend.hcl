bucket       = "REPLACE_ME-devops-task-tfstate"
key          = "production/terraform.tfstate"
region       = "ap-southeast-1"
encrypt      = true
use_lockfile = true # native S3 state locking, no DynamoDB table needed
