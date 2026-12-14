variable "prefix" { type = string }
variable "region" { type = string }
variable "zones" { type = list(string) }
variable "labels" { type = map(string) }
variable "subnet_id" { type = string }
variable "k3s_tag" { type = string }
variable "sa_email" { type = string }
variable "registry_host" { type = string }
variable "server_ip" { type = string }
variable "server_machine_type" { type = string }
variable "agent_machine_type" { type = string }
variable "agent_spot" {
  description = "Spot VMs for agents (~70% cheaper, can be preempted; MIG recreates them)"
  type        = bool
  default     = false
}
variable "image" {
  type    = string
  default = "debian-cloud/debian-12"
}
variable "k3s_channel" {
  type    = string
  default = "stable"
}
variable "k3s_version" {
  description = "Pin like v1.34.2+k3s1; empty = latest of k3s_channel at first boot"
  type        = string
  default     = ""
}
variable "agents_min" { type = number }
variable "agents_max" { type = number }
variable "autoscale_cpu_target" { type = number }
variable "peak_schedules" {
  description = "Variant scheduled-peaks: cron windows when more agents are kept warm"
  type = map(object({
    schedule     = string
    duration_sec = number
    min_replicas = number
    description  = string
  }))
}
variable "time_zone" { type = string }
