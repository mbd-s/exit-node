output "region" {
  description = "Value for AWS_REGION in the Pi's settings."
  value       = var.region
}

output "dashboard_url" {
  description = "CloudWatch dashboard."
  value       = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${aws_cloudwatch_dashboard.exitnode.dashboard_name}"
}
