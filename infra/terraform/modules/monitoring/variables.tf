variable "project_id" { type = string }
variable "prefix" { type = string }
variable "alert_email" {
  description = "Pass at apply time: TF_VAR_alert_email=you@example.com (not committed)"
  type        = string
  default     = ""
}
variable "cpu_alarm_threshold" {
  description = "Variant: alarm CPU 60%"
  type        = number
}
variable "error_5xx_per_min" {
  description = "Variant: alarm 5xx > 5/min"
  type        = number
}
variable "latency_p95_ms" {
  type    = number
  default = 1000
}
variable "lb_host" { type = string }
variable "forwarding_rule_name" { type = string }
variable "rpo_hours" { type = number }
