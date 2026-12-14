# ADR-0008: GitHub Actions → GCP with OIDC (Workload Identity Federation), deploy over IAP SSH

- Status: accepted
- Date: 2026-12-06

## Context
CI must push images and deploy to a cluster whose API server has no public endpoint. No long-lived keys are allowed.

## Decision
- A WIF pool `github` with an OIDC provider that only accepts tokens whose `repository` claim is this repository. The CI service account `<prefix>-ci` can be impersonated only by that principal set.
- The CI SA has: Artifact Registry writer (on the repo), IAP tunnel user, `compute.viewer`, OS Admin Login **on the k3s server instance only**, and `serviceAccountUser` on the k3s SA.
- Deploy: `deploy/deploy.sh` renders `deploy/k8s` with the new image (tag = git SHA, immutable). It streams the manifests over `gcloud compute ssh --tunnel-through-iap` and runs `kubectl apply -k` + `rollout status --timeout=300s` on the server. On failure it runs `rollout undo` and fails the job. A smoke test then checks that `/info` reports the new SHA through the LB.
- Rollback: the `rollback` workflow (`previous` = `rollout undo`, or any earlier SHA tag).
- Cloud Build with its own SA (`<prefix>-build`) is kept for manual builds from Cloud Shell, where `docker push` was blocked.

## Alternatives considered
- **JSON key in GitHub Secrets:** long-lived, leak-prone, and forbidden by the assignment.
- **Public k3s API + kubeconfig secret:** exposes 6443 to the internet.
- **Self-hosted runner inside the VPC:** no SSH needed, but one more VM to patch and pay for.

## Consequences
- GitHub holds only non-secret configuration (`vars.GCP_WIF_PROVIDER`, `vars.GCP_CI_SA`, `vars.GCP_PROJECT_ID`, `vars.APP_URL`).
- Deploys depend on IAP and OS Login being available. The rollback workflow uses the same path.
