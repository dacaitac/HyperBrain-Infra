# External watcher for HyperBrain: it lives in AWS, so it still alerts when the
# OCI host (cluster and Grafana) is gone. Free-tier sized: 10 standard alarms.
terraform {
  required_version = ">= 1.7"
  required_providers {
    aws     = { source = "hashicorp/aws", version = "~> 5.0" }
    archive = { source = "hashicorp/archive", version = "~> 2.0" }
  }
  backend "local" {}
}

provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "alert_email" {
  type        = string
  description = "Backup channel. SNS sends a confirmation link that must be clicked."
}

variable "ntfy_topic" {
  type      = string
  sensitive = true
}

locals {
  tags = { project = "hyperbrain", managed_by = "terraform" }

  dlqs = toset([
    "sync-events-dlq.fifo", "apple-commands-dlq.fifo", "apple-commands-results-dlq.fifo",
    "user-commands-dlq.fifo", "core-events-dlq",
  ])
  # Only queues with a live consumer: core-events has none and would alarm forever.
  consumed = toset([
    "sync-events.fifo", "apple-commands.fifo", "apple-commands-results.fifo", "user-commands.fifo",
  ])
}

resource "aws_sns_topic" "alerts" {
  name = "hyperbrain-alerts"
  tags = local.tags
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_cloudwatch_metric_alarm" "heartbeat" {
  alarm_name          = "hyperbrain-heartbeat-missing"
  alarm_description   = "The OCI host or its monitoring stopped reporting"
  namespace           = "HyperBrain"
  metric_name         = "Heartbeat"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
  tags                = local.tags
}

# Alarms on growth, not on size: a reviewed message left in a DLQ stays quiet and
# the next failure still notifies.
resource "aws_cloudwatch_metric_alarm" "dlq" {
  for_each            = local.dlqs
  alarm_name          = "hyperbrain-new-in-${replace(each.key, ".fifo", "")}"
  alarm_description   = "New messages reached ${each.key}"
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  tags                = local.tags

  metric_query {
    id          = "growth"
    expression  = "DIFF(visible)"
    label       = "New messages"
    return_data = true
  }
  metric_query {
    id = "visible"
    metric {
      namespace   = "AWS/SQS"
      metric_name = "ApproximateNumberOfMessagesVisible"
      dimensions  = { QueueName = each.key }
      period      = 300
      stat        = "Maximum"
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "stuck" {
  for_each            = local.consumed
  alarm_name          = "hyperbrain-stuck-${replace(each.key, ".fifo", "")}"
  alarm_description   = "Oldest message in ${each.key} has waited over 30 minutes"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateAgeOfOldestMessage"
  dimensions          = { QueueName = each.key }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1800
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
  tags                = local.tags
}

# ── Push to the phone: SNS -> Lambda -> ntfy ─────────────────────────────────
data "archive_file" "forwarder" {
  type        = "zip"
  source_file = "${path.module}/lambda/forwarder.py"
  output_path = "${path.module}/.build/forwarder.zip"
}

resource "aws_iam_role" "forwarder" {
  name = "hyperbrain-alert-forwarder"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "forwarder_logs" {
  role       = aws_iam_role.forwarder.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_lambda_function" "forwarder" {
  function_name    = "hyperbrain-alert-forwarder"
  role             = aws_iam_role.forwarder.arn
  runtime          = "python3.12"
  architectures    = ["arm64"]
  handler          = "forwarder.handler"
  filename         = data.archive_file.forwarder.output_path
  source_code_hash = data.archive_file.forwarder.output_base64sha256
  timeout          = 20
  environment {
    variables = { NTFY_TOPIC = var.ntfy_topic }
  }
  tags = local.tags
}

resource "aws_lambda_permission" "sns" {
  statement_id  = "AllowSNS"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.forwarder.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alerts.arn
}

resource "aws_sns_topic_subscription" "push" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.forwarder.arn
}

# ── Heartbeat writer: can only publish metrics in the HyperBrain namespace ───
resource "aws_iam_user" "heartbeat" {
  name = "hyperbrain-heartbeat"
  tags = local.tags
}

resource "aws_iam_user_policy" "heartbeat" {
  name = "put-heartbeat"
  user = aws_iam_user.heartbeat.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "cloudwatch:PutMetricData"
      Resource  = "*"
      Condition = { StringEquals = { "cloudwatch:namespace" = "HyperBrain" } }
    }]
  })
}

resource "aws_iam_access_key" "heartbeat" {
  user = aws_iam_user.heartbeat.name
}

output "heartbeat_access_key_id" {
  value     = aws_iam_access_key.heartbeat.id
  sensitive = true
}

output "heartbeat_secret_access_key" {
  value     = aws_iam_access_key.heartbeat.secret
  sensitive = true
}
