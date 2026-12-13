data "aws_caller_identity" "current" {}

locals {
  account_id  = data.aws_caller_identity.current.account_id
  github_oidc = "token.actions.githubusercontent.com"

  # The OIDC subject each CI role trusts.
  github_subjects = {
    plan  = "${var.github_subject_prefix}:pull_request"
    apply = "${var.github_subject_prefix}:ref:refs/heads/main"
  }

  monitoring_state = "exitnode/monitoring.tfstate"
  bootstrap_state  = "exitnode/bootstrap.tfstate"

  topic_arn     = "arn:aws:sns:${var.region}:${local.account_id}:exitnode-alerts"
  alarm_arns    = "arn:aws:cloudwatch:${var.region}:${local.account_id}:alarm:exitnode-*"
  dashboard_arn = "arn:aws:cloudwatch::${local.account_id}:dashboard/exitnode"
}

# The cards' access keys are created outside OpenTofu so the secrets stay out of state.
resource "aws_iam_user" "pi" {
  name = "exitnode-pi"
}

data "aws_iam_policy_document" "put_metric_data" {
  statement {
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"] # PutMetricData doesn't support resource-level permissions.

    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = [var.namespace]
    }
  }
}

resource "aws_iam_user_policy" "put_metric_data" {
  name   = "put-exitnode-metrics"
  user   = aws_iam_user.pi.name
  policy = data.aws_iam_policy_document.put_metric_data.json
}

# An account can have only one provider per URL, so it's owned by the account's
# base configuration rather than by this project.
data "aws_iam_openid_connect_provider" "github" {
  url = "https://${local.github_oidc}"
}

data "aws_iam_policy_document" "github_trust" {
  for_each = local.github_subjects

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc}:sub"
      values   = [each.value]
    }
  }
}

data "aws_iam_policy_document" "monitoring_read" {
  statement {
    sid       = "ListState"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.state_bucket}"]

    # The bucket holds other projects' state too. OpenTofu needs ListBucket so
    # that S3 answers a missing state object with 404 rather than 403.
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["exitnode/*"]
    }
  }

  statement {
    sid     = "ReadState"
    actions = ["s3:GetObject"]
    resources = [
      "arn:aws:s3:::${var.state_bucket}/${local.monitoring_state}",
      "arn:aws:s3:::${var.state_bucket}/${local.bootstrap_state}",
    ]
  }

  # Planning takes the state lock too. OpenTofu reads the lock file back
  # before deleting it, to check that the lock is still its own.
  statement {
    sid       = "LockState"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::${var.state_bucket}/${local.monitoring_state}.tflock"]
  }

  statement {
    sid = "ReadTopic"
    actions = [
      "sns:GetTopicAttributes",
      "sns:ListTagsForResource",
      "sns:ListSubscriptionsByTopic",
      "sns:GetSubscriptionAttributes",
    ]
    resources = [local.topic_arn, "${local.topic_arn}:*"]
  }

  statement {
    sid       = "ReadAlarms"
    actions   = ["cloudwatch:DescribeAlarms", "cloudwatch:ListTagsForResource"]
    resources = ["*"] # DescribeAlarms doesn't support resource-level permissions.
  }

  statement {
    sid       = "ReadDashboard"
    actions   = ["cloudwatch:GetDashboard"]
    resources = [local.dashboard_arn]
  }
}

data "aws_iam_policy_document" "monitoring_write" {
  statement {
    sid       = "WriteState"
    actions   = ["s3:PutObject"]
    resources = ["arn:aws:s3:::${var.state_bucket}/${local.monitoring_state}"]
  }

  statement {
    sid = "ManageTopic"
    actions = [
      "sns:CreateTopic",
      "sns:DeleteTopic",
      "sns:SetTopicAttributes",
      "sns:TagResource",
      "sns:UntagResource",
      "sns:Subscribe",
      "sns:Unsubscribe",
      "sns:SetSubscriptionAttributes",
    ]
    resources = [local.topic_arn, "${local.topic_arn}:*"]
  }

  statement {
    sid = "ManageAlarms"
    actions = [
      "cloudwatch:PutMetricAlarm",
      "cloudwatch:DeleteAlarms",
      "cloudwatch:TagResource",
      "cloudwatch:UntagResource",
    ]
    resources = [local.alarm_arns]
  }

  statement {
    sid       = "ManageDashboard"
    actions   = ["cloudwatch:PutDashboard", "cloudwatch:DeleteDashboards"]
    resources = [local.dashboard_arn]
  }
}

resource "aws_iam_role" "github" {
  for_each = local.github_subjects

  name               = "exitnode-github-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.github_trust[each.key].json
}

resource "aws_iam_role_policy" "monitoring_read" {
  for_each = local.github_subjects

  name   = "monitoring-read"
  role   = aws_iam_role.github[each.key].name
  policy = data.aws_iam_policy_document.monitoring_read.json
}

resource "aws_iam_role_policy" "monitoring_write" {
  name   = "monitoring-write"
  role   = aws_iam_role.github["apply"].name
  policy = data.aws_iam_policy_document.monitoring_write.json
}
