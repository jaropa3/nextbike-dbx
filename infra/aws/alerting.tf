# --- Alerting: source freshness -------------------------------------------------
# Catches what the Lambda "Errors" metric cannot: citybik.es answering HTTP 200 with a
# frozen snapshot (seen 2026-12-01), and the Lambda not running at all - the alarm
# treats "no successful run logged" as breaching, so silence is never read as health.

resource "aws_sns_topic" "alerts" {
  name = "${var.project_name}-alerts"
}

# Terraform cannot confirm an email subscription: after apply, click the link AWS
# sends. Until then it stays PendingConfirmation and every alarm goes nowhere.
resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# Reads the JSON run summary logged by lambda_handler.py (run_summary_logger).
resource "aws_cloudwatch_log_metric_filter" "source_lag" {
  name           = "${var.project_name}-source-lag"
  log_group_name = aws_cloudwatch_log_group.ingest.name
  pattern        = "{ ($.event = \"ingestion_run\") && ($.status = \"ok\") }"

  metric_transformation {
    name      = "SourceLagSeconds"
    namespace = "${var.project_name}/ingest"
    value     = "$.source_lag_seconds"
    unit      = "Seconds"
    # No default_value on purpose: publishing 0 when nothing matched would turn
    # "Lambda not running" into "data perfectly fresh".
  }
}

resource "aws_cloudwatch_metric_alarm" "source_stale" {
  alarm_name        = "${var.project_name}-ingest-source-stale"
  alarm_description = "Newest citybik.es snapshot older than 15 min, or no successful ingest run logged. See docs/runbook.md."

  namespace   = aws_cloudwatch_log_metric_filter.source_lag.metric_transformation[0].namespace
  metric_name = aws_cloudwatch_log_metric_filter.source_lag.metric_transformation[0].name
  statistic   = "Maximum"

  # citybik.es re-stamps roughly once a minute, so a healthy lag stays under ~2 min.
  # 900 s for 3 x 5 min absorbs a slow source hour without paging; worst-case time
  # to detect is ~30 min after the source freezes (15 min to cross + 15 min to confirm).
  period              = 300
  evaluation_periods  = 3
  threshold           = 900
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"

  # Off-season (Dec-Feb) the frozen API is expected: the alarm still evaluates and shows
  # ALARM in the console, it just stops emailing. One variable flip, nothing destroyed.
  actions_enabled = !var.off_season
  alarm_actions   = [aws_sns_topic.alerts.arn]
  ok_actions      = [aws_sns_topic.alerts.arn]
}
