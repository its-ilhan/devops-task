environment                 = "production"
instance_type               = "t3.small"
log_retention_days          = 30
initial_image               = "ghcr.io/REPLACE_ME/devops-task:0.1.0"
github_repository           = "REPLACE_ME/devops-task"
github_environment          = "production"
create_github_oidc_provider = false # already created by the staging stack
