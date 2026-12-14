output "repository_url" {
  value = "${google_artifact_registry_repository.repo.location}-docker.pkg.dev/${google_artifact_registry_repository.repo.project}/${google_artifact_registry_repository.repo.repository_id}"
}
output "registry_host" { value = "${google_artifact_registry_repository.repo.location}-docker.pkg.dev" }
