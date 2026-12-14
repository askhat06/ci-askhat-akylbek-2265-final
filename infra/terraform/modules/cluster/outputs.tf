output "server_name" { value = google_compute_instance.server.name }
output "server_zone" { value = google_compute_instance.server.zone }
output "server_ip" { value = google_compute_address.server.address }
output "instance_group" { value = google_compute_region_instance_group_manager.agents.instance_group }
output "mig_name" { value = google_compute_region_instance_group_manager.agents.name }
