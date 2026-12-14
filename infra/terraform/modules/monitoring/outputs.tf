output "dashboard_id" { value = google_monitoring_dashboard.main.id }
output "uptime_check_id" { value = google_monitoring_uptime_check_config.https.uptime_check_id }
