# Bootstrap stack: long-lived things that must survive `terraform destroy` of
# the platform (../): the CI identity. State: same bucket, prefix "bootstrap".
#   1) ./state-bucket.sh        (creates the state bucket with gcloud)
#   2) terraform init && terraform apply   (in this folder)
#   3) cd .. && terraform init && terraform apply
terraform {
  required_version = ">= 1.11"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
  }
  backend "gcs" {
    bucket = "ci-askhat-akylbek-2265-tfstate"
    prefix = "bootstrap"
  }
}

variable "project_id" {
  type    = string
  default = "ci-askhat-akylbek-2265"
}
variable "prefix" {
  type    = string
  default = "ci-askhat-akylbek-2265"
}
variable "github_repo" {
  description = "owner/name: the only repository allowed to act as the CI service account"
  type        = string
  default     = "askhat06/ci-askhat-akylbek-2265-final"
}

provider "google" {
  project = var.project_id
  region  = "us-central1"
}

resource "google_project_service" "api" {
  for_each           = toset(["iam.googleapis.com", "iamcredentials.googleapis.com", "sts.googleapis.com", "cloudresourcemanager.googleapis.com"])
  service            = each.value
  disable_on_destroy = false
}

resource "google_service_account" "ci" {
  account_id   = "${var.prefix}-ci"
  display_name = "GitHub Actions via Workload Identity Federation"
  depends_on   = [google_project_service.api]
}

resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github"
  display_name              = "GitHub Actions"
  depends_on                = [google_project_service.api]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "GitHub OIDC"
  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
  }
  # tokens from any other repository are rejected by the provider itself
  attribute_condition = "assertion.repository == '${var.github_repo}'"
  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "ci_wif" {
  service_account_id = google_service_account.ci.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository/${var.github_repo}"
}

output "wif_provider" {
  description = "-> GitHub repo variable GCP_WIF_PROVIDER"
  value       = google_iam_workload_identity_pool_provider.github.name
}
output "ci_service_account" {
  description = "-> GitHub repo variable GCP_CI_SA"
  value       = google_service_account.ci.email
}
