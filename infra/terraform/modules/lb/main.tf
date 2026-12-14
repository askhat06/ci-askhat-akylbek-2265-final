# Global external Application Load Balancer (Envoy based) -> k3s agents :80
# (servicelb -> Traefik ingress -> app pods). HTTPS only: port 80 redirects.
# Cloud Armor in front: OWASP SQLi/XSS rules + per-IP rate limit.

resource "google_compute_global_address" "lb" {
  name = "${var.prefix}-lb-ip"
}

locals {
  domain = var.domain != "" ? var.domain : "${replace(google_compute_global_address.lb.address, ".", "-")}.sslip.io"
}

resource "google_compute_health_check" "readyz" {
  name                = "${var.prefix}-readyz"
  check_interval_sec  = 10
  timeout_sec         = 5
  healthy_threshold   = 2
  unhealthy_threshold = 3
  http_health_check {
    port         = 80
    request_path = "/readyz" # app checks DB + bucket
  }
  log_config {
    enable = true
  }
}

resource "google_compute_security_policy" "edge" {
  count       = var.enable_cloud_armor ? 1 : 0
  name        = "${var.prefix}-armor"
  description = "WAF + rate limiting in front of campus-app"

  rule {
    action      = "deny(403)"
    priority    = 1000
    description = "OWASP SQL injection"
    match {
      expr {
        expression = "evaluatePreconfiguredWaf('sqli-v33-stable', {'sensitivity': 1})"
      }
    }
  }

  rule {
    action      = "deny(403)"
    priority    = 1100
    description = "OWASP XSS"
    match {
      expr {
        expression = "evaluatePreconfiguredWaf('xss-v33-stable', {'sensitivity': 1})"
      }
    }
  }

  rule {
    action      = "throttle"
    priority    = 2000
    description = "Per-IP rate limit"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
    rate_limit_options {
      conform_action = "allow"
      exceed_action  = "deny(429)"
      enforce_on_key = "IP"
      rate_limit_threshold {
        count        = var.rate_limit_per_minute
        interval_sec = 60
      }
    }
  }

  rule {
    action      = "allow"
    priority    = 2147483647
    description = "default allow"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
  }
}

resource "google_compute_backend_service" "app" {
  name                            = "${var.prefix}-backend"
  load_balancing_scheme           = "EXTERNAL_MANAGED"
  protocol                        = "HTTP"
  port_name                       = "http"
  timeout_sec                     = 30
  connection_draining_timeout_sec = 30
  health_checks                   = [google_compute_health_check.readyz.id]
  security_policy                 = var.enable_cloud_armor ? google_compute_security_policy.edge[0].id : null

  backend {
    group           = var.instance_group
    balancing_mode  = "UTILIZATION"
    max_utilization = 0.8
    capacity_scaler = 1.0
  }

  log_config {
    enable      = true
    sample_rate = 1.0
  }
}

resource "google_compute_url_map" "https" {
  name            = "${var.prefix}-https"
  default_service = google_compute_backend_service.app.id
}

resource "google_compute_url_map" "redirect" {
  name = "${var.prefix}-http-redirect"
  default_url_redirect {
    https_redirect         = true
    redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
    strip_query            = false
  }
}

# Google-managed certificate (needs DNS -> LB IP; sslip.io does that for free)
resource "google_compute_managed_ssl_certificate" "managed" {
  name = "${var.prefix}-cert"
  managed {
    domains = [local.domain]
  }
}

# Fallback for clients that hit the bare IP (no SNI match): self-signed
resource "tls_private_key" "fallback" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "fallback" {
  private_key_pem       = tls_private_key.fallback.private_key_pem
  validity_period_hours = 24 * 90
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  subject {
    common_name  = local.domain
    organization = "campus-app (self-signed fallback)"
  }
}

resource "google_compute_ssl_certificate" "fallback" {
  name_prefix = "${var.prefix}-selfsigned-"
  private_key = tls_private_key.fallback.private_key_pem
  certificate = tls_self_signed_cert.fallback.cert_pem
  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_ssl_policy" "modern" {
  name            = "${var.prefix}-tls12"
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"
}

resource "google_compute_target_https_proxy" "https" {
  name             = "${var.prefix}-https-proxy"
  url_map          = google_compute_url_map.https.id
  ssl_certificates = [google_compute_ssl_certificate.fallback.id, google_compute_managed_ssl_certificate.managed.id]
  ssl_policy       = google_compute_ssl_policy.modern.id
}

resource "google_compute_target_http_proxy" "redirect" {
  name    = "${var.prefix}-http-proxy"
  url_map = google_compute_url_map.redirect.id
}

resource "google_compute_global_forwarding_rule" "https" {
  name                  = "${var.prefix}-https"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_address            = google_compute_global_address.lb.id
  port_range            = "443"
  target                = google_compute_target_https_proxy.https.id
}

resource "google_compute_global_forwarding_rule" "http" {
  name                  = "${var.prefix}-http"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_address            = google_compute_global_address.lb.id
  port_range            = "80"
  target                = google_compute_target_http_proxy.redirect.id
}
