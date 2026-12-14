variable "prefix" { type = string }
variable "region" { type = string }
variable "labels" { type = map(string) }
variable "backup_retention_days" { type = number }
variable "attachments_nearline_days" {
  type    = number
  default = 30
}
variable "k3s_member" { type = string }
variable "db_member" { type = string }
variable "force_destroy" {
  description = "true only for the final teardown / destroy->apply test (deletes all objects)"
  type        = bool
  default     = false
}
