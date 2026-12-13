output "namespace" {
  description = "CloudWatch namespace, read by the monitoring stack and the Pis' CW_NAMESPACE setting."
  value       = var.namespace
}

output "iam_user" {
  description = "IAM user to create the Pis' access keys for."
  value       = aws_iam_user.pi.name
}

output "plan_role_arn" {
  description = "Role pull requests assume to plan, for the AWS_PLAN_ROLE_ARN GitHub variable."
  value       = aws_iam_role.github["plan"].arn
}

output "apply_role_arn" {
  description = "Role main assumes to apply, for the AWS_APPLY_ROLE_ARN GitHub variable."
  value       = aws_iam_role.github["apply"].arn
}
