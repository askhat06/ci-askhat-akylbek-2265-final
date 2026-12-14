output "network_id" { value = google_compute_network.vpc.id }
output "network_name" { value = google_compute_network.vpc.name }
output "subnet_ids" { value = { for k, s in google_compute_subnetwork.tier : k => s.id } }
output "subnet_cidrs" { value = { for k, s in google_compute_subnetwork.tier : k => s.ip_cidr_range } }
output "k3s_tag" { value = local.k3s_tag }
output "db_tag" { value = local.db_tag }
