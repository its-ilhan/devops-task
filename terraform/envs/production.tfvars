environment                 = "production"
instance_type               = "t3.small"
log_retention_days          = 30
initial_image               = "ghcr.io/its-ilhan/devops-task:0.1.0"
github_repository           = "its-ilhan/devops-task"
github_environment          = "production"
create_github_oidc_provider = false # already created by the staging stack
