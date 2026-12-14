variable "project_id" { type = string }
variable "prefix" { type = string }
variable "labels" { type = map(string) }
variable "ci_sa_email" {
  description = "CI service account created by the bootstrap stack"
  type        = string
}
variable "secret_versions" {
  description = "Per-secret version counter; bump one (e.g. db-app-rw-password = 2) to rotate it"
  type        = map(number)
  default     = {}
}
variable "db_password_length" {
  description = "Variant: password minimum 12 -> generated passwords are longer"
  type        = number
  default     = 24
}
