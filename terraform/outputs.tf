output "instance_id" {
  description = "Set as the GitHub variable EC2_INSTANCE_ID."
  value       = aws_instance.app.id
}

output "app_url" {
  description = "Public URL of the app."
  value       = "http://${aws_instance.app.public_ip}"
}

output "log_group" {
  value = aws_cloudwatch_log_group.app.name
}

output "github_deploy_role_arn" {
  description = "Set as the GitHub variable AWS_DEPLOY_ROLE_ARN."
  value       = aws_iam_role.github_deploy.arn
}
