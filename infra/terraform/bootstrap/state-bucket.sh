#!/usr/bin/env bash
# One-time: private, versioned bucket for Terraform state (run in Cloud Shell).
# Kept outside Terraform on purpose (chicken-and-egg). State has no secret
# values (write-only attributes), but it is still treated as sensitive.
set -euo pipefail
P=${1:-ci-askhat-akylbek-2265}
gcloud storage buckets create "gs://$P-tfstate" --project="$P" --location=us-central1 \
  --uniform-bucket-level-access --public-access-prevention --default-storage-class=STANDARD
gcloud storage buckets update "gs://$P-tfstate" --versioning --update-labels="project=$P,managed-by=bootstrap"
echo "state bucket gs://$P-tfstate ready"
