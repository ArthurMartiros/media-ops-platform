# Minimal dev API monitoring: one alarm when the ALB has no healthy media-api
# target, notifying one SNS topic.
#
# The email subscription is created manually in the AWS Console after the
# topic exists (it must be confirmed from the inbox), so it is not managed
# here. Runbook: docs/deployment/dev-api.md

locals {
  alerts_topic_name     = "${var.project_name}-${var.environment}-alerts"
  api_health_alarm_name = "${var.project_name}-${var.environment}-api-healthy-hosts"

  # Built from the name (not the alarm resource) so the topic policy does not
  # depend on the alarm.
  api_health_alarm_arn = "arn:aws:cloudwatch:${var.aws_region}:${data.aws_caller_identity.current.account_id}:alarm:${local.api_health_alarm_name}"
}

resource "aws_sns_topic" "alerts" {
  name = local.alerts_topic_name
}

# Replaces the default topic policy: only CloudWatch, acting for this
# account's API health alarm, may publish.
resource "aws_sns_topic_policy" "alerts" {
  arn = aws_sns_topic.alerts.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowApiHealthAlarmPublish"
      Effect    = "Allow"
      Principal = { Service = "cloudwatch.amazonaws.com" }
      Action    = "sns:Publish"
      Resource  = aws_sns_topic.alerts.arn
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = local.api_health_alarm_arn }
      }
    }]
  })
}

# ALARM when fewer than 1 healthy target for 2 consecutive minutes.
resource "aws_cloudwatch_metric_alarm" "api_healthy_hosts" {
  alarm_name        = local.api_health_alarm_name
  alarm_description = "media-api (dev) has no healthy ALB target"

  namespace   = "AWS/ApplicationELB"
  metric_name = "HealthyHostCount"
  dimensions = {
    LoadBalancer = aws_lb.api.arn_suffix
    TargetGroup  = aws_lb_target_group.api.arn_suffix
  }

  statistic           = "Minimum"
  period              = 60
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  # ALB metrics may be absent while the API is idle (no requests), so missing
  # data must not trigger false alarms.
  treat_missing_data = "notBreaching"

  # Notify only on entering ALARM.
  actions_enabled = true
  alarm_actions   = [aws_sns_topic.alerts.arn]
}
