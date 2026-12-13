variable "state_bucket" {
  description = "S3 bucket holding the OpenTofu state, the same one as in ../backend.hcl."
  type        = string
}

variable "region" {
  description = "AWS region for the monitoring stack. The Pi's AWS_REGION setting must match."
  type        = string
}

variable "github_subject_prefix" {
  description = "OIDC subject prefix of the GitHub repository whose workflows may plan and apply the monitoring stack, from `gh api repos/<owner>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix`."
  type        = string

  validation {
    condition     = startswith(var.github_subject_prefix, "repo:")
    error_message = "Use the repository's sub_claim_prefix, which starts with \"repo:\"."
  }
}

variable "namespace" {
  description = "CloudWatch namespace the Pis publish to. The monitoring stack reads it from this stack's state."
  type        = string
  default     = "ExitNode"
}
