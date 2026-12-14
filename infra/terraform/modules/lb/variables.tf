variable "prefix" { type = string }
variable "instance_group" { type = string }
variable "domain" {
  description = "Hostname for the Google-managed certificate; empty = <ip-with-dashes>.sslip.io"
  type        = string
  default     = ""
}
variable "enable_cloud_armor" {
  type    = bool
  default = true
}
variable "rate_limit_per_minute" {
  description = "Per client IP, enforced by Cloud Armor (keep above the load-test rate)"
  type        = number
  default     = 6000
}
