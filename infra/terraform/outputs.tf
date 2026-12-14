output "app_url" { value = module.lb.url }
output "lb_ip" { value = module.lb.ip }
output "k3s_server" { value = "${module.cluster.server_name} (${module.cluster.server_zone}, ${module.cluster.server_ip})" }
output "db_nodes" { value = module.database.node_ips }
output "db_primary_ip" { value = module.database.primary_ip }
output "registry" { value = module.registry.repository_url }
output "bucket" { value = module.storage.bucket }
output "ci_service_account" { value = local.ci_sa_email }
output "variant_summary" {
  value = {
    rpo_hours             = var.rpo_hours
    rto_minutes           = var.rto_minutes
    backup_retention_days = var.backup_retention_days
    hpa_cpu_target        = var.hpa_cpu_target
    cpu_alarm             = var.cpu_alarm_threshold
    error_5xx_per_min     = var.error_5xx_per_min
    password_min_length   = var.password_min_length
  }
}
