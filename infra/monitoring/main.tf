data "terraform_remote_state" "bootstrap" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "exitnode/bootstrap.tfstate"
    region = var.region
  }
}

locals {
  namespace   = data.terraform_remote_state.bootstrap.outputs.namespace
  metric_name = "Status"

  status_codes = "0 = healthy, 1 = tailnet offline with internet up, 2 = Tailscale needs login (machine removed or key expired)"
}

resource "aws_sns_topic" "alerts" {
  name = "exitnode-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_cloudwatch_metric_alarm" "missing" {
  for_each = var.hosts

  alarm_name        = "exitnode-${each.key}-missing"
  alarm_description = "${each.key} has sent no status for 20 minutes: the Pi is off, has no internet, or can't reach AWS. See RUNBOOK.md, \"When the Pi is unreachable\"."

  namespace   = local.namespace
  metric_name = local.metric_name
  dimensions = {
    Host = each.key
  }

  statistic           = "SampleCount"
  period              = 300
  evaluation_periods  = 4
  datapoints_to_alarm = 4
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"

  actions_enabled = each.value.alerts_enabled
  alarm_actions   = [aws_sns_topic.alerts.arn]
  ok_actions      = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "unhealthy" {
  for_each = var.hosts

  alarm_name        = "exitnode-${each.key}-unhealthy"
  alarm_description = "${each.key} reports a problem for 10 minutes. The value in this message is the status code: ${local.status_codes}."

  namespace   = local.namespace
  metric_name = local.metric_name
  dimensions = {
    Host = each.key
  }

  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  treat_missing_data  = "notBreaching" # Missing data is the other alarm's job.

  actions_enabled = each.value.alerts_enabled
  alarm_actions   = [aws_sns_topic.alerts.arn]
  ok_actions      = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_dashboard" "exitnode" {
  dashboard_name = "exitnode"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 24
        height = 6
        properties = {
          title   = "Status (${local.status_codes}; gaps mean no status arrived)"
          region  = var.region
          view    = "timeSeries"
          stat    = "Maximum"
          period  = 300
          metrics = [for host in keys(var.hosts) : [local.namespace, local.metric_name, "Host", host]]
          yAxis   = { left = { min = 0, max = 2 } }
        }
      },
      {
        type   = "alarm"
        x      = 0
        y      = 6
        width  = 24
        height = 3
        properties = {
          title = "Alarms"
          alarms = concat(
            [for a in aws_cloudwatch_metric_alarm.missing : a.arn],
            [for a in aws_cloudwatch_metric_alarm.unhealthy : a.arn],
          )
        }
      },
    ]
  })
}
