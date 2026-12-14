# ADR-0003: k3s server + regional MIG of agents, Google ALB → servicelb → Traefik

- Status: accepted
- Date: 2026-12-06

## Context
Variant: `k3s-on-autoscaled-vms`, HPA at 50% CPU, traffic pattern `scheduled-peaks`
(seating lists are checked in the morning before exams and published in the evening).
The free trial allows 8 vCPUs at a time.

## Decision
- One k3s **server** VM (fixed IP 10.92.10.10, zone a), tainted `CriticalAddonsOnly`, so app pods run only on agents.
- **Agents** in a regional managed instance group over zones a and b, built from an instance template whose startup script reads the join token from Secret Manager.
- **Two scaling levels:** the HPA scales pods 2..6 at 50% CPU. The MIG autoscaler scales agents 2..3 on CPU (target 60%) and has **scaling schedules** that keep 3 agents warm in the exam windows (07:30–12:30 Mon–Sat, 18:00–21:00 Sun–Fri, Asia/Almaty).
- **Ingress path:** the global external Application LB sends traffic to the MIG's named port `http:80`. k3s servicelb exposes Traefik on port 80 of every node, and Traefik routes the `Ingress` to the `campus-app` Service.
- **Autohealing** uses a TCP:80 check, so a database outage (which makes `/readyz` fail) never makes the MIG recreate healthy nodes. The LB uses HTTP `/readyz`.

## Alternatives considered
- **GKE:** less work, but it is not the variant, and the control-plane fee does not fit the budget.
- **NodePort + LB on a high port:** works, but skips the Ingress that the assignment asks for.
- **Cluster autoscaler for k3s:** needs a cloud provider integration. CPU-based MIG autoscaling plus schedules is simpler and fits a predictable peak pattern.

## Consequences
- The control plane is a single VM in zone a. If it is down, running pods keep serving (kube-proxy rules and Traefik stay up), but nothing can be rescheduled. Recovery is `terraform apply` (a new server with the same IP and token, then a redeploy from git). This is the main accepted HA gap.
- A node removed by scale-in leaves a NotReady Node object, which a reaper timer on the server deletes after 10 minutes.
- Pending pods do not trigger node scale-out (the MIG only sees VM CPU). The schedules cover the known peaks, and the HPA maximum is sized to fit on 3 agents.
