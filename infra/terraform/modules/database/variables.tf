variable "prefix" { type = string }
variable "region" { type = string }
variable "labels" { type = map(string) }
variable "subnet_id" { type = string }
variable "app_cidr" { type = string }
variable "db_cidr" { type = string }
variable "db_tag" { type = string }
variable "sa_email" { type = string }
variable "backup_bucket" { type = string }
variable "machine_type" { type = string }
variable "image" {
  type    = string
  default = "debian-cloud/debian-12"
}
variable "data_disk_gb" {
  type    = number
  default = 10
}
variable "pg_major" {
  type    = number
  default = 18
}
variable "rpo_hours" {
  description = "Variant RPO: snapshots and pg_dump run this often"
  type        = number
}
variable "backup_retention_days" { type = number }
variable "nodes" {
  description = "PostgreSQL nodes: name suffix => zone, fixed IP, initial role"
  type = map(object({
    zone = string
    ip   = string
    role = string
  }))
}
