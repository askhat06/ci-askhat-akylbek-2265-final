# Alerts (variant thresholds), an uptime check through the load balancer,
# a "backup is missing" alert built from a log-based metric, one dashboard.

locals {
  channels = var.alert_email == "" ? [] : [google_monitoring_notification_channel.email[0].id]
  lb_filter = join(" AND ", [
    "resource.type = \"https_lb_rule\"",
    "resource.label.forwarding_rule_name = \"${var.forwarding_rule_name}\"",
  ])
}

resource "google_monitoring_notification_channel" "email" {
  count        = var.alert_email == "" ? 0 : 1
  display_name = "${var.prefix} on-call email"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }
}

resource "google_monitoring_alert_policy" "cpu" {
  display_name          = "${var.prefix} VM CPU > ${var.cpu_alarm_threshold * 100}%"
  combiner              = "OR"
  severity              = "WARNING"
  notification_channels = local.channels
  conditions {
    display_name = "CPU utilization above ${var.cpu_alarm_threshold * 100}% for 5 min"
    condition_threshold {
      filter          = "resource.type = \"gce_instance\" AND metric.type = \"compute.googleapis.com/instance/cpu/utilization\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.cpu_alarm_threshold
      duration        = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }
  documentation {
    mime_type = "text/markdown"
    content   = "A VM is above the variant CPU threshold. Check `kubectl top pods -n campus`, HPA and the MIG size. Runbook: docs/runbooks/drills.md"
  }
}

resource "google_monitoring_alert_policy" "errors_5xx" {
  display_name          = "${var.prefix} LB 5xx > ${var.error_5xx_per_min}/min"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = local.channels
  conditions {
    display_name = "5xx responses per minute at the load balancer"
    condition_threshold {
      filter          = "${local.lb_filter} AND metric.type = \"loadbalancing.googleapis.com/https/request_count\" AND metric.label.response_code_class = 500"
      comparison      = "COMPARISON_GT"
      threshold_value = var.error_5xx_per_min
      duration        = "0s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_DELTA"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }
  alert_strategy {
    auto_close = "1800s"
  }
  documentation {
    mime_type = "text/markdown"
    content   = "Users get 5xx. Look at LB logs (jsonPayload.statusDetails) and app logs with the same trace id (request_id). If it started right after a deploy: rollback workflow."
  }
}

resource "google_monitoring_alert_policy" "latency" {
  display_name          = "${var.prefix} LB p95 latency > ${var.latency_p95_ms} ms"
  combiner              = "OR"
  severity              = "WARNING"
  notification_channels = local.channels
  conditions {
    display_name = "p95 total latency"
    condition_threshold {
      filter          = "${local.lb_filter} AND metric.type = \"loadbalancing.googleapis.com/https/total_latencies\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.latency_p95_ms
      duration        = "300s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_PERCENTILE_95"
        cross_series_reducer = "REDUCE_MAX"
      }
    }
  }
}

resource "google_monitoring_uptime_check_config" "https" {
  display_name     = "${var.prefix} HTTPS /readyz"
  timeout          = "10s"
  period           = "60s"
  selected_regions = ["USA_OREGON", "USA_IOWA", "EUROPE"]
  http_check {
    path         = "/readyz"
    port         = 443
    use_ssl      = true
    validate_ssl = false # self-signed fallback until the managed cert is ACTIVE
  }
  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.project_id
      host       = var.lb_host
    }
  }
}

resource "google_monitoring_alert_policy" "uptime" {
  display_name          = "${var.prefix} site down (uptime check)"
  combiner              = "OR"
  severity              = "CRITICAL"
  notification_channels = local.channels
  conditions {
    display_name = "/readyz failing from 2+ regions"
    condition_threshold {
      filter          = "resource.type = \"uptime_url\" AND metric.type = \"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id = \"${google_monitoring_uptime_check_config.https.uptime_check_id}\""
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      duration        = "120s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.host"]
      }
    }
  }
}

# pg-backup logs "backup ok: ..." to journald -> Ops Agent -> Cloud Logging
resource "google_logging_metric" "backup_ok" {
  name        = "${var.prefix}-pg-backup-ok"
  description = "Successful pg_dump uploads to the bucket"
  filter      = "resource.type=\"gce_instance\" AND (jsonPayload.MESSAGE:\"backup ok:\" OR jsonPayload.message:\"backup ok:\")"
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
  }
}

resource "google_monitoring_alert_policy" "backup_missing" {
  display_name          = "${var.prefix} no DB backup for ${var.rpo_hours + 1}h (RPO ${var.rpo_hours}h)"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = local.channels
  conditions {
    display_name = "no successful pg-backup log line"
    condition_absent {
      filter   = "resource.type = \"gce_instance\" AND metric.type = \"logging.googleapis.com/user/${google_logging_metric.backup_ok.name}\""
      duration = "${(var.rpo_hours + 1) * 3600}s"
      aggregations {
        alignment_period     = "3600s"
        per_series_aligner   = "ALIGN_SUM"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }
}

# App RED metrics from the app's own JSON request logs (shipped by Ops Agent)
resource "google_logging_metric" "app_requests" {
  name   = "${var.prefix}-app-requests"
  filter = "log_id(\"campus_app\") AND jsonPayload.msg=\"request\""
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    labels {
      key        = "status"
      value_type = "STRING"
    }
  }
  label_extractors = {
    status = "EXTRACT(jsonPayload.status)"
  }
}

resource "google_logging_metric" "app_latency" {
  name            = "${var.prefix}-app-latency-ms"
  filter          = "log_id(\"campus_app\") AND jsonPayload.msg=\"request\""
  value_extractor = "EXTRACT(jsonPayload.duration_ms)"
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "DISTRIBUTION"
    unit        = "ms"
  }
  bucket_options {
    exponential_buckets {
      num_finite_buckets = 32
      growth_factor      = 1.5
      scale              = 1
    }
  }
}

resource "google_monitoring_alert_policy" "db_disk" {
  display_name          = "${var.prefix} DB disk > 80%"
  combiner              = "OR"
  severity              = "WARNING"
  notification_channels = local.channels
  conditions {
    display_name = "disk used on a PostgreSQL VM"
    condition_threshold {
      filter          = "resource.type = \"gce_instance\" AND metric.type = \"agent.googleapis.com/disk/percent_used\" AND metric.label.state = \"used\" AND metadata.user_labels.role = \"db\""
      comparison      = "COMPARISON_GT"
      threshold_value = 80
      duration        = "300s"
      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }
}

resource "google_monitoring_dashboard" "main" {
  dashboard_json = jsonencode({
    displayName = "${var.prefix} overview"
    mosaicLayout = {
      columns = 12
      tiles = [
        { xPos = 0, yPos = 0, width = 6, height = 4, widget = {
          title = "LB requests/s by response class"
          xyChart = { dataSets = [{ plotType = "STACKED_AREA", timeSeriesQuery = { timeSeriesFilter = {
            filter      = "${local.lb_filter} AND metric.type = \"loadbalancing.googleapis.com/https/request_count\""
            aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_RATE", crossSeriesReducer = "REDUCE_SUM", groupByFields = ["metric.label.response_code_class"] }
          } } }] }
        } },
        { xPos = 6, yPos = 0, width = 6, height = 4, widget = {
          title = "LB latency p50 / p95 (ms)"
          xyChart = { dataSets = [
            { plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
              filter      = "${local.lb_filter} AND metric.type = \"loadbalancing.googleapis.com/https/total_latencies\""
              aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_PERCENTILE_50", crossSeriesReducer = "REDUCE_MAX" }
            } } },
            { plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
              filter      = "${local.lb_filter} AND metric.type = \"loadbalancing.googleapis.com/https/total_latencies\""
              aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_PERCENTILE_95", crossSeriesReducer = "REDUCE_MAX" }
            } } }
          ] }
        } },
        { xPos = 0, yPos = 4, width = 6, height = 4, widget = {
          title = "VM CPU utilization (alarm at ${var.cpu_alarm_threshold * 100}%)"
          xyChart = {
            dataSets = [{ plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
              filter      = "resource.type = \"gce_instance\" AND metric.type = \"compute.googleapis.com/instance/cpu/utilization\""
              aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_MEAN" }
            } } }]
            thresholds = [{ value = var.cpu_alarm_threshold }]
          }
        } },
        { xPos = 6, yPos = 4, width = 6, height = 4, widget = {
          title = "k3s agents in the MIG (autoscaler + exam-peak schedule)"
          xyChart = { dataSets = [{ plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
            filter      = "resource.type = \"instance_group\" AND metric.type = \"compute.googleapis.com/instance_group/size\""
            aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_MEAN" }
          } } }] }
        } },
        { xPos = 0, yPos = 8, width = 6, height = 4, widget = {
          title = "Disk used % (Ops Agent)"
          xyChart = { dataSets = [{ plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
            filter      = "resource.type = \"gce_instance\" AND metric.type = \"agent.googleapis.com/disk/percent_used\" AND metric.label.state = \"used\""
            aggregation = { alignmentPeriod = "300s", perSeriesAligner = "ALIGN_MEAN" }
          } } }] }
        } },
        { xPos = 6, yPos = 8, width = 6, height = 4, widget = {
          title = "Successful DB backups (per hour)"
          xyChart = { dataSets = [{ plotType = "STACKED_BAR", timeSeriesQuery = { timeSeriesFilter = {
            filter      = "metric.type = \"logging.googleapis.com/user/${google_logging_metric.backup_ok.name}\""
            aggregation = { alignmentPeriod = "3600s", perSeriesAligner = "ALIGN_SUM", crossSeriesReducer = "REDUCE_SUM" }
          } } }] }
        } },
        { xPos = 0, yPos = 12, width = 6, height = 4, widget = {
          title = "App RED: requests/s by status (from app logs)"
          xyChart = { dataSets = [{ plotType = "STACKED_AREA", timeSeriesQuery = { timeSeriesFilter = {
            filter      = "metric.type = \"logging.googleapis.com/user/${google_logging_metric.app_requests.name}\""
            aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_RATE", crossSeriesReducer = "REDUCE_SUM", groupByFields = ["metric.label.status"] }
          } } }] }
        } },
        { xPos = 6, yPos = 12, width = 6, height = 4, widget = {
          title = "App RED: duration p95 (ms, from app logs)"
          xyChart = { dataSets = [{ plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
            filter      = "metric.type = \"logging.googleapis.com/user/${google_logging_metric.app_latency.name}\""
            aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_PERCENTILE_95", crossSeriesReducer = "REDUCE_MAX" }
          } } }] }
        } },
        { xPos = 0, yPos = 16, width = 6, height = 4, widget = {
          title = "Pods: HPA replicas and container restarts (pushed by k3s server)"
          xyChart = { dataSets = [
            { plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
              filter      = "metric.type = \"custom.googleapis.com/campus/hpa_replicas\""
              aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_MEAN" }
            } } },
            { plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
              filter      = "metric.type = \"custom.googleapis.com/campus/pod_restarts\""
              aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_MAX" }
            } } }
          ] }
        } },
        { xPos = 6, yPos = 16, width = 6, height = 4, widget = {
          title = "Node memory used %"
          xyChart = { dataSets = [{ plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
            filter      = "resource.type = \"gce_instance\" AND metric.type = \"agent.googleapis.com/memory/percent_used\" AND metric.label.state = \"used\""
            aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_MEAN" }
          } } }] }
        } },
        { xPos = 0, yPos = 20, width = 6, height = 4, widget = {
          title = "PostgreSQL connections (Ops Agent)"
          xyChart = { dataSets = [{ plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
            filter      = "metric.type = \"workload.googleapis.com/postgresql.backends\""
            aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_MEAN" }
          } } }] }
        } },
        { xPos = 6, yPos = 20, width = 6, height = 4, widget = {
          title = "Replication lag: bytes the replica is behind (Ops Agent)"
          xyChart = { dataSets = [{ plotType = "LINE", timeSeriesQuery = { timeSeriesFilter = {
            filter      = "metric.type = \"workload.googleapis.com/postgresql.replication.data_delay\""
            aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_MAX" }
          } } }] }
        } },
      ]
    }
  })
}
