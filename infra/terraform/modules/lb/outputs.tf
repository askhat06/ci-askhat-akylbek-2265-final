output "ip" { value = google_compute_global_address.lb.address }
output "domain" { value = local.domain }
output "url" { value = "https://${local.domain}" }
output "backend_service_name" { value = google_compute_backend_service.app.name }
output "url_map_name" { value = google_compute_url_map.https.name }
output "forwarding_rule_name" { value = google_compute_global_forwarding_rule.https.name }
