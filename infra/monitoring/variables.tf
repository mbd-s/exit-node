variable "state_bucket" {
  description = "S3 bucket holding the OpenTofu state, the same one as in ../backend.hcl."
  type        = string
}

variable "region" {
  description = "AWS region for the metrics, alarms, and SNS topic. The Pi's AWS_REGION setting must match."
  type        = string
}

variable "alert_email" {
  description = "Email address that receives alarm notifications."
  type        = string
  sensitive   = true
}

variable "hosts" {
  description = "Exit node machines, keyed by hostname. Set in hosts.auto.tfvars."
  type = map(object({
    alerts_enabled = bool
  }))
}
