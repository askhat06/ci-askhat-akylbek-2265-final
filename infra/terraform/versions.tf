terraform {
  # 1.11+ for write-only attributes (secret values never land in state)
  required_version = ">= 1.11"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.4"
    }
  }

  # State lives in a private, versioned bucket created once by bootstrap/state-bucket.sh
  backend "gcs" {
    bucket = "ci-askhat-akylbek-2265-tfstate"
    prefix = "prod"
  }
}

provider "google" {
  project        = var.project_id
  region         = var.region
  default_labels = local.labels
}
