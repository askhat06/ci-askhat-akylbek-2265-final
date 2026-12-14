locals {
  ci_sa_email = "${var.prefix}-ci@${var.project_id}.iam.gserviceaccount.com"
  labels = {
    project    = var.prefix
    managed-by = "terraform"
    env        = "prod"
  }
  apis = [
    "compute.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com", # signed URLs (signBlob)
    "secretmanager.googleapis.com",
    "artifactregistry.googleapis.com",
    "containerscanning.googleapis.com", # vulnerability scanning in the registry
    "cloudbuild.googleapis.com",
    "iap.googleapis.com",
    "oslogin.googleapis.com",
    "monitoring.googleapis.com",
    "logging.googleapis.com",
    "cloudresourcemanager.googleapis.com",
  ]
}

resource "google_project_service" "api" {
  for_each           = toset(local.apis)
  service            = each.value
  disable_on_destroy = false
}

module "network" {
  source                  = "./modules/network"
  prefix                  = var.prefix
  region                  = var.region
  vpc_cidr                = var.vpc_cidr
  subnets                 = var.subnets
  policy_association_name = var.fw_policy_association_name
  depends_on              = [google_project_service.api]
}

module "security" {
  source          = "./modules/security"
  project_id      = var.project_id
  prefix          = var.prefix
  labels          = local.labels
  ci_sa_email     = local.ci_sa_email
  secret_versions = var.secret_versions
  depends_on      = [google_project_service.api]
}

module "storage" {
  source                = "./modules/storage"
  prefix                = var.prefix
  region                = var.region
  labels                = local.labels
  backup_retention_days = var.backup_retention_days
  force_destroy         = var.bucket_force_destroy
  k3s_member            = module.security.sa_members["k3s"]
  db_member             = module.security.sa_members["db"]
}

module "registry" {
  source = "./modules/registry"
  prefix = var.prefix
  region = var.region
  labels = local.labels
  reader_members = {
    k3s = module.security.sa_members["k3s"]
  }
  writer_members = {
    ci    = "serviceAccount:${local.ci_sa_email}"
    build = module.security.sa_members["build"]
  }
}

# Cloud Build (manual builds from Cloud Shell) reads uploaded sources from this bucket
resource "google_storage_bucket_iam_member" "build_sources" {
  bucket = "${var.project_id}_cloudbuild"
  role   = "roles/storage.objectViewer"
  member = module.security.sa_members["build"]
}

module "database" {
  source                = "./modules/database"
  prefix                = var.prefix
  region                = var.region
  labels                = local.labels
  subnet_id             = module.network.subnet_ids["db"]
  app_cidr              = var.subnets["app"]
  db_cidr               = var.subnets["db"]
  db_tag                = module.network.db_tag
  sa_email              = module.security.sa_emails["db"]
  backup_bucket         = module.storage.bucket
  machine_type          = var.db_machine_type
  rpo_hours             = var.rpo_hours
  backup_retention_days = var.backup_retention_days
  nodes = {
    a = { zone = var.zones[0], ip = cidrhost(var.subnets["db"], 10), role = "primary" }
    b = { zone = var.zones[1], ip = cidrhost(var.subnets["db"], 11), role = "replica" }
  }
  # secrets must have a version before the VMs boot and read them
  depends_on = [module.security]
}

module "cluster" {
  source               = "./modules/cluster"
  prefix               = var.prefix
  region               = var.region
  zones                = var.zones
  labels               = local.labels
  subnet_id            = module.network.subnet_ids["app"]
  k3s_tag              = module.network.k3s_tag
  sa_email             = module.security.sa_emails["k3s"]
  registry_host        = module.registry.registry_host
  server_ip            = cidrhost(var.subnets["app"], 10)
  server_machine_type  = var.server_machine_type
  agent_machine_type   = var.agent_machine_type
  agent_spot           = var.agent_spot
  k3s_version          = var.k3s_version
  agents_min           = var.agents_min
  agents_max           = var.agents_max
  autoscale_cpu_target = var.autoscale_cpu_target
  peak_schedules       = var.peak_schedules
  time_zone            = var.time_zone
  depends_on           = [module.security, module.registry]
}

# CI may log in (with sudo) to the k3s server only, through IAP
resource "google_compute_instance_iam_member" "ci_server_login" {
  zone          = module.cluster.server_zone
  instance_name = module.cluster.server_name
  role          = "roles/compute.osAdminLogin"
  member        = "serviceAccount:${local.ci_sa_email}"
}

module "lb" {
  source         = "./modules/lb"
  prefix         = var.prefix
  instance_group = module.cluster.instance_group
  domain         = var.domain
}

module "monitoring" {
  source               = "./modules/monitoring"
  project_id           = var.project_id
  prefix               = var.prefix
  alert_email          = var.alert_email
  cpu_alarm_threshold  = var.cpu_alarm_threshold
  error_5xx_per_min    = var.error_5xx_per_min
  lb_host              = module.lb.ip
  forwarding_rule_name = module.lb.forwarding_rule_name
  rpo_hours            = var.rpo_hours
  depends_on           = [google_project_service.api]
}
