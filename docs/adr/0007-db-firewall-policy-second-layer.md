# ADR-0007: A network firewall policy around the DB subnet, evaluated before the VPC rules

- Status: accepted
- Date: 2026-12-06

## Context
The assignment asks for a second layer in front of the DB tier (NACL on AWS, a
deny-by-default firewall policy on GCP). The first layer is the tag-based VPC rules
(`k3s-node` → `db` on 5432).

## Decision
Global network firewall policy `<prefix>-db-policy`, associated with the VPC, with
enforcement order `BEFORE_CLASSIC_FIREWALL`:

| Priority | Match (dest 10.92.20.0/24) | Action |
|---|---|---|
| 1000 | src 10.92.10.0/24 tcp:5432 | goto_next |
| 1010 | src 10.92.20.0/24 tcp:5432 | goto_next |
| 1020 | src 35.235.240.0/20 tcp:22 (IAP) | goto_next |
| 2000 | src 0.0.0.0/0 all | deny (logged) |

`goto_next` means "this layer allows it, let the VPC rules decide". A packet to the DB must pass both layers.

## Alternatives considered
- **`allow` in the policy:** would skip the tag check of layer 1.
- **Hierarchical (org) policy:** needs org-level admin and affects other projects.

## Consequences
- Even if someone adds a broad VPC rule by mistake, the DB subnet stays closed to anything except the app subnet, its peer and IAP.
- The deny rule is logged, which is the evidence for "DB unreachable from the public tier".
