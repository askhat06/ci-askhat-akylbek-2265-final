# Personal variant -> configuration. No secrets in this file (alert e-mail too:
# export TF_VAR_alert_email=... before apply).
project_id = "ci-askhat-akylbek-2265"
prefix     = "ci-askhat-akylbek-2265"
region     = "us-central1"
zones      = ["us-central1-a", "us-central1-b"]

vpc_cidr = "10.92.0.0/16"
subnets = {
  public = "10.92.1.0/24"
  app    = "10.92.10.0/24"
  db     = "10.92.20.0/24"
}
# fill in from the describe command in variables.tf (console picked the name)
# fw_policy_association_name = "..."

# 2 DB + 1 server + up to 3 agents = 6 vCPU, +2 surge during a rolling update = 8 (trial limit)
db_machine_type     = "g1-small"
server_machine_type = "g1-small"
agent_machine_type  = "g1-small"

# variant
rpo_hours             = 4
rto_minutes           = 30
backup_retention_days = 30
agents_min            = 2
agents_max            = 3
autoscale_cpu_target  = 0.6
hpa_cpu_target        = 50
cpu_alarm_threshold   = 0.6
error_5xx_per_min     = 5
password_min_length   = 12
time_zone             = "Asia/Almaty"
peak_schedules = {
  # exam seating lists are checked in the morning before exams (Mon-Sat)
  exam-morning = {
    schedule     = "30 7 * * 1-6"
    duration_sec = 5 * 3600
    min_replicas = 3
    description  = "Exam days 07:30-12:30: keep 3 agents warm"
  }
  # seating plans are published the evening before
  publish-evening = {
    schedule     = "0 18 * * 0-5"
    duration_sec = 3 * 3600
    min_replicas = 3
    description  = "Seating publication 18:00-21:00"
  }
}

fw_policy_association_name = "ci-askhat-akylbek-2265-db-policy-assoc"
