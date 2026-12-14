# Self-managed PostgreSQL (variant): primary + streaming replica in two zones,
# private IPs only, data on a separate persistent disk with a snapshot every
# RPO hours kept for 30 days, plus pg_dump to the bucket (see db-startup.sh).

locals {
  primary_ip = one([for n in var.nodes : n.ip if n.role == "primary"])
}

resource "google_compute_address" "db" {
  for_each     = var.nodes
  name         = "${var.prefix}-db-${each.key}-ip"
  region       = var.region
  subnetwork   = var.subnet_id
  address_type = "INTERNAL"
  address      = each.value.ip
}

resource "google_compute_resource_policy" "snapshots" {
  name   = "${var.prefix}-db-snapshots"
  region = var.region
  snapshot_schedule_policy {
    schedule {
      hourly_schedule {
        hours_in_cycle = var.rpo_hours
        start_time     = "00:00"
      }
    }
    retention_policy {
      max_retention_days    = var.backup_retention_days
      on_source_disk_delete = "KEEP_AUTO_SNAPSHOTS"
    }
    snapshot_properties {
      labels            = var.labels
      storage_locations = [var.region]
      guest_flush       = false
    }
  }
}

resource "google_compute_disk" "data" {
  for_each = var.nodes
  name     = "${var.prefix}-db-${each.key}-data"
  zone     = each.value.zone
  type     = "pd-balanced"
  size     = var.data_disk_gb
  labels   = merge(var.labels, { role = "pgdata" })
}

resource "google_compute_disk_resource_policy_attachment" "data" {
  for_each = var.nodes
  name     = google_compute_resource_policy.snapshots.name
  disk     = google_compute_disk.data[each.key].name
  zone     = each.value.zone
}

resource "google_compute_instance" "db" {
  for_each                  = var.nodes
  name                      = "${var.prefix}-db-${each.key}"
  zone                      = each.value.zone
  machine_type              = var.machine_type
  tags                      = [var.db_tag]
  labels                    = merge(var.labels, { role = "db", db-role = each.value.role })
  allow_stopping_for_update = true

  boot_disk {
    initialize_params {
      image = var.image
      size  = 10
      type  = "pd-balanced"
    }
  }

  attached_disk {
    source      = google_compute_disk.data[each.key].id
    device_name = "pgdata"
  }

  network_interface {
    subnetwork = var.subnet_id
    network_ip = google_compute_address.db[each.key].address
    # no access_config => no public IP
  }

  service_account {
    email  = var.sa_email
    scopes = ["cloud-platform"] # real limits come from IAM roles on the SA
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    db-role                = each.value.role
    primary-host           = local.primary_ip
    backup-bucket          = var.backup_bucket
    secret-prefix          = var.prefix
    app-subnet             = var.app_cidr
    db-subnet              = var.db_cidr
    pg-major               = tostring(var.pg_major)
    startup-script         = file("${path.module}/../../../scripts/db-startup.sh")
  }

  # the role label/metadata changes during a failover drill; don't fight it
  lifecycle {
    ignore_changes = [metadata["db-role"], labels["db-role"]]
  }
}
