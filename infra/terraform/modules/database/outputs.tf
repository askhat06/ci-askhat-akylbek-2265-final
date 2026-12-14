output "primary_ip" { value = local.primary_ip }
output "node_ips" { value = { for k, a in google_compute_address.db : k => a.address } }
output "instance_names" { value = { for k, i in google_compute_instance.db : k => i.name } }
