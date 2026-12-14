# One private bucket, two prefixes with different owners:
#   attachments/  app (k3s SA): read/write, -> Nearline after 30 days
#   backups/      DB VMs: write + read only (cannot delete), deleted after 30 days

locals {
  bucket = "${var.prefix}-data"
}

resource "google_storage_bucket" "data" {
  name                        = local.bucket
  location                    = upper(var.region)
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  labels                      = var.labels
  force_destroy               = var.force_destroy

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      age            = var.attachments_nearline_days
      matches_prefix = ["attachments/"]
    }
    action {
      type          = "SetStorageClass"
      storage_class = "NEARLINE"
    }
  }

  lifecycle_rule {
    condition {
      age            = var.backup_retention_days
      matches_prefix = ["backups/"]
    }
    action {
      type = "Delete"
    }
  }

  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 30
    }
    action {
      type = "Delete"
    }
  }
}

resource "google_storage_bucket_iam_member" "k3s_attachments" {
  bucket = google_storage_bucket.data.name
  role   = "roles/storage.objectUser"
  member = var.k3s_member
  condition {
    title      = "attachments-only"
    expression = "resource.name.startsWith('projects/_/buckets/${local.bucket}/objects/attachments/')"
  }
}

resource "google_storage_bucket_iam_member" "db_backups_write" {
  bucket = google_storage_bucket.data.name
  role   = "roles/storage.objectCreator"
  member = var.db_member
  condition {
    title      = "backups-write"
    expression = "resource.name.startsWith('projects/_/buckets/${local.bucket}/objects/backups/')"
  }
}

resource "google_storage_bucket_iam_member" "db_backups_read" {
  bucket = google_storage_bucket.data.name
  role   = "roles/storage.objectViewer"
  member = var.db_member
  condition {
    title      = "backups-read"
    expression = "resource.name.startsWith('projects/_/buckets/${local.bucket}/objects/backups/')"
  }
}
