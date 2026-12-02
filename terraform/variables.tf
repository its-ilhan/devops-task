variable "aws_region" {
  type        = string
  description = "AWS region to deploy into."
  default     = "ap-southeast-1"
}

variable "project" {
  type        = string
  description = "Project name, used as a prefix for resource names."
  default     = "devops-task"
}

variable "environment" {
  type        = string
  description = "Environment name (staging or production)."
  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be \"staging\" or \"production\"."
  }
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type. t3.micro is Free Tier eligible in most regions."
  default     = "t3.micro"
}

variable "root_volume_gb" {
  type        = number
  description = "Root EBS volume size in GB."
  default     = 8
}

variable "allowed_http_cidrs" {
  type        = list(string)
  description = "CIDR blocks allowed to reach the app on port 80."
  default     = ["0.0.0.0/0"]
}

variable "initial_image" {
  type        = string
  description = "Container image started at boot, e.g. ghcr.io/<owner>/devops-task:0.1.0. CI replaces it on every deploy."
}

variable "log_retention_days" {
  type        = number
  description = "CloudWatch Logs retention in days."
  default     = 14
}

variable "github_repository" {
  type        = string
  description = "GitHub repo (owner/name) allowed to deploy via OIDC."
}

variable "github_environment" {
  type        = string
  description = "GitHub Actions environment name that is allowed to assume the deploy role."
  default     = "production"
}

variable "create_github_oidc_provider" {
  type        = bool
  description = "Create the GitHub OIDC provider. It is one per AWS account: set false for the second environment in the same account."
  default     = true
}
