# ADR-0004: HTTPS with a Google-managed certificate on an sslip.io name, self-signed fallback

- Status: accepted
- Date: 2026-12-06

## Context
The LB must serve HTTPS. I do not own a domain, and a self-signed certificate alone gives every visitor a browser warning.

## Decision
- The LB has a static global IP. Its hostname is `<ip-with-dashes>.sslip.io`, a public wildcard DNS that resolves to the embedded IP.
- A **Google-managed certificate** for that hostname is attached to the HTTPS proxy, together with a **self-signed fallback** (Terraform `tls` provider) for clients that use the bare IP.
- SSL policy `MODERN`, minimum TLS 1.2. Port 80 only answers with a 301 redirect to HTTPS.

## Alternatives considered
- **Self-signed only:** allowed by the assignment, but browsers warn on every visit.
- **Buy a domain + Cloud DNS:** the cleanest option. It costs money and takes time to set up, so it is noted as the production choice.

## Consequences
- The managed certificate needs about 15–60 minutes after the first apply to become ACTIVE. Until then the fallback is served.
- The service depends on a third-party DNS (sslip.io). For production: own domain + Cloud DNS.
- The self-signed private key is in Terraform state. It protects nothing valuable, and the state bucket is private anyway.
