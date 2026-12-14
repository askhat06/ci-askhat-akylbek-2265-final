variable "project_id" { type = string }
variable "region" { type = string }
variable "zones" {
  description = "Two zones: DB primary/replica and the agent MIG are spread over them"
  type        = list(string)
}
variable "prefix" { type = string }

# ---- network ----
variable "vpc_cidr" { type = string }
variable "subnets" { type = map(string) }
variable "fw_policy_association_name" {
  description = "Existing association name: gcloud compute network-firewall-policies describe <prefix>-db-policy --global --format='value(associations[0].name)'"
  type        = string
}

# ---- compute sizing (free trial: max 8 vCPUs running at once) ----
variable "db_machine_type" { type = string }
variable "server_machine_type" { type = string }
variable "agent_machine_type" { type = string }
variable "agent_spot" {
  type    = bool
  default = false
}
variable "k3s_version" {
  type    = string
  default = ""
}

# ---- variant ----
variable "rpo_hours" { type = number }
variable "rto_minutes" { type = number }
variable "backup_retention_days" { type = number }
variable "agents_min" { type = number }
variable "agents_max" { type = number }
variable "autoscale_cpu_target" { type = number }
variable "hpa_cpu_target" { type = number }
variable "cpu_alarm_threshold" { type = number }
variable "error_5xx_per_min" { type = number }
variable "password_min_length" { type = number }
variable "peak_schedules" {
  type = map(object({
    schedule     = string
    duration_sec = number
    min_replicas = number
    description  = string
  }))
}
variable "time_zone" { type = string }

# ---- operations ----
variable "alert_email" {
  description = "Set with TF_VAR_alert_email at apply time; never committed"
  type        = string
  default     = ""
}
variable "secret_versions" {
  description = "Rotation: bump one secret's counter, e.g. { db-app-rw-password = 2 }"
  type        = map(number)
  default     = {}
}
variable "domain" {
  type    = string
  default = ""
}
variable "bucket_force_destroy" {
  description = "Set true (TF_VAR_bucket_force_destroy=true) before a destroy test or the final teardown"
  type        = bool
  default     = false
}
