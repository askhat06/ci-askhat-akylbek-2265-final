# Private Docker registry with vulnerability scanning and a real (not dry-run)
# cleanup policy: keep the 5 newest images, delete the rest after 7 days.

resource "google_artifact_registry_repository" "repo" {
  repository_id          = "${var.prefix}-repo"
  location               = var.region
  format                 = "DOCKER"
  mode                   = "STANDARD_REPOSITORY"
  description            = "campus-app images (tag = git SHA)"
  labels                 = var.labels
  cleanup_policy_dry_run = false

  cleanup_policies {
    id     = "keep-5-newest"
    action = "KEEP"
    most_recent_versions {
      keep_count = 5
    }
  }

  cleanup_policies {
    id     = "delete-older-than-7d"
    action = "DELETE"
    condition {
      tag_state  = "ANY"
      older_than = "604800s"
    }
  }

  vulnerability_scanning_config {
    enablement_config = "INHERITED"
  }
}

resource "google_artifact_registry_repository_iam_member" "reader" {
  for_each   = var.reader_members
  location   = google_artifact_registry_repository.repo.location
  repository = google_artifact_registry_repository.repo.name
  role       = "roles/artifactregistry.reader"
  member     = each.value
}

resource "google_artifact_registry_repository_iam_member" "writer" {
  for_each   = var.writer_members
  location   = google_artifact_registry_repository.repo.location
  repository = google_artifact_registry_repository.repo.name
  role       = "roles/artifactregistry.writer"
  member     = each.value
}
