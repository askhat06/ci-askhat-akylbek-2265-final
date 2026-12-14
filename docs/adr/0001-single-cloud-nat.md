# ADR-0001: One Cloud NAT for both zones

- Status: accepted
- Date: 2026-12-06

## Context
The app and db tiers have no public IPs, but they must reach the internet for
apt (security updates, PostgreSQL from PGDG), the k3s installer and the Ops
Agent. The variant budget is $40/month.

## Decision
One regional Cloud NAT (`<prefix>-nat` on `<prefix>-router`) that serves only the
`app` and `db` subnets, automatic IPs, Standard network tier. Private Google
Access is on for `app` and `db`, so traffic to Google APIs (Secret Manager,
Artifact Registry, GCS, Monitoring) does not go through NAT at all.

## Alternatives considered
- **One NAT per zone (AWS style):** on GCP, Cloud NAT is a regional, software-defined
  service, not a VM per zone, so a second NAT adds cost without removing a zonal
  single point of failure.
- **No NAT, public IPs on nodes:** breaks "no 0.0.0.0/0 inbound except the LB" and widens the attack surface.
- **Pre-baked images (no outbound internet):** best for security, but too much image pipeline work for this project.

## Consequences
- Cheapest compliant option (~$1/day for the gateway with our 5–6 VMs, plus data processing).
- Cloud NAT is managed by Google per region, so losing one zone does not take egress down.
- The public subnet stays empty: the global external ALB is a Google edge service and needs no subnet. This is documented in the report as "public tier = Google front end".
