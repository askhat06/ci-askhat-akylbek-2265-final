# ADR-0002: Build the foundation by hand first, then adopt it with Terraform `import` blocks

- Status: accepted
- Date: 2026-12-06

## Context
I was new to GCP and wanted to understand every console screen. The assignment
requires everything in Terraform, and `destroy → apply` must rebuild the platform.

## Decision
The network, firewall, bucket, service accounts, secrets and registry were first
created in the console (lessons 1–6, logged step by step). They are described in
Terraform modules and adopted with `import {}` blocks (`infra/terraform/imports.tf`).
Everything created after that (VMs, MIG, LB, monitoring, WIF) exists only in Terraform.

## Alternatives considered
- **Delete the manual resources and apply from scratch:** simpler, but loses the chance to diff the console result against the code.
- **`terraformer` / `gcloud beta resource-config bulk-export`:** generates unreadable code without modules.

## Consequences
- The first `terraform plan` shows imports plus a few in-place updates (labels, rule names, the APIs list). That diff is the evidence that console and code match.
- After the first apply, the import blocks are no-ops. The reproducibility test (`destroy → apply`) runs on the pure-code version.
- The secret values made by hand are replaced by Terraform-generated versions (ADR-0006).
