
variable "backend_port_web" {
  description = "Backend application port"
  type        = number
  default     = 8443
}
variable "caddy_node_ips" {
  description = "Private IPs of production web backends in sn-dmzprivate-webservice (10.101.0.0/24)"
  type        = list(string)
  default     = [ "10.101.0.126" ]
}
variable "oci_certificate_id" {
  description = "OCID of the public TLS certificate in OCI Certificates service for port 443"
  type        = string
  default     = null
}
variable "blocked_cidrs" {
  description = "Malicious or untrusted CIDR ranges to block at the edge"
  type        = list(string)
  default     = ["203.0.113.0/24", "198.51.100.14/32"]
}
variable "trusted_admin_cidrs" {
  description = "Corporate/VPN CIDRs permitted to access /admin or /metrics paths"
  type        = list(string)
  default     = ["192.0.2.0/24"]
}
variable "allowed_countries" {
  description = "ISO 3166-1 alpha-2 country codes allowed to access the application"
  type        = list(string)
  default     = ["AU", "NZ"]
}


# For outbound data protection
data "oci_waf_protection_capabilities" "delasoft_outbound" {
  compartment_id    = local.compartments_by_name["cmp-network"].id
  type              = "RESPONSE_PROTECTION_CAPABILITY"
  is_latest_version = [true]
}


# ########################################################################################################################
# CERTIFICATES
# ########################################################################################################################
# loaded by hand using console into a vault on OCI
# --------------------------------------------------------
#  - delasoft-public-cert (cert.pem)             /etc/letsencrypt/live/delasoft.com.au/cert.pem
#  - delasoft-public-chain (chain.pem)           /etc/letsencrypt/live/delasoft.com.au/chain.pem
#  - delasoft-public-privkey (privkey.pem)       /etc/letsencrypt/live/delasoft.com.au/privkey.pem
#  - caddy-internal-root-ca (caddy-root.crt)     /var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt
#  - caddy-internal-int-root-ca (caddy-root.crt) /var/lib/caddy/.local/share/caddy/pki/authorities/local/intermediate.crt + /var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt
# ... then OCIDs of the above used in the data modules below ...
data "oci_secrets_secretbundle" "public_cert" {
  secret_id = "ocid1.vaultsecret.oc1.ap-sydney-1.amaaaaaad6sphmqacdoz4to5qxaov6gxrtfipjj3l6bycitrwmnbcac3x5aa"
}
data "oci_secrets_secretbundle" "public_chain" {
  secret_id = "ocid1.vaultsecret.oc1.ap-sydney-1.amaaaaaad6sphmqaknz52fjjq5lq26omlauvnv4245ytvvvc7wm5mxsv5zcq"
}
data "oci_secrets_secretbundle" "public_privkey" {
  secret_id = "ocid1.vaultsecret.oc1.ap-sydney-1.amaaaaaad6sphmqaupqhu4xiwsnu7ztksybiysutiw7gmezhxy4m5cxqqcra"
}
data "oci_secrets_secretbundle" "caddy_ca" {
  secret_id = "ocid1.vaultsecret.oc1.ap-sydney-1.amaaaaaad6sphmqaanefet5fvjkkk72h5lf4gc63lwjv66ub4jxclrsllvzq"
}



# ########################################################################################################################
# NSG and rules for the edge load balancer
# ########################################################################################################################
# Create stateful NSG so Load Balancer accepts only 80/443 from the internet and forwards
#  only to the private web service subnet on var.backend_web_port.

# Public Edge Load Balancer NSG in cmp-dmzpublic
resource "oci_core_network_security_group" "nsg_lb_edge" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = local.vcn_id
  display_name   = "nsg-lb-edge-dmzpublic"
}
# LB NSG: Allow Inbound HTTPS from Internet (WAF inspects inline at the LB)
resource "oci_core_network_security_group_security_rule" "lb_ingress_https" {
  network_security_group_id = oci_core_network_security_group.nsg_lb_edge.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "0.0.0.0/0"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 443
      max = 443
    }
  }
}
# Allow HTTP (80) from Internet solely for 301 redirect to HTTPS
resource "oci_core_network_security_group_security_rule" "lb_ingress_http" {
  network_security_group_id = oci_core_network_security_group.nsg_lb_edge.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "0.0.0.0/0"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 80
      max = 80
    }
  }
}
# LB NSG: Allow Outbound HTTPS only to Caddy NSG
resource "oci_core_network_security_group_security_rule" "lb_egress_to_caddy" {
  network_security_group_id = oci_core_network_security_group.nsg_lb_edge.id
  direction                 = "EGRESS"
  protocol                  = "6"
  destination               = oci_core_network_security_group.nsg_webservice.id
  destination_type          = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = var.backend_port_web
      max = var.backend_port_web
    }
  }
}

# Private DMZ Web Service NSG in cmp-dmzprivate (attach used by backend compute/instances)
resource "oci_core_network_security_group" "nsg_webservice" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = local.vcn_id
  display_name   = "nsg-webservice-dmzprivate"
}
# Allow SSH from admin infra
resource "oci_core_network_security_group_security_rule" "ingress_ssh" {
  network_security_group_id = oci_core_network_security_group.nsg_webservice.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "10.11.1.234/32"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 22
      max = 22
    }
  }
}
# Allow LB NSG -> Backend NSG on backend_port_web
resource "oci_core_network_security_group_security_rule" "lb_egress_to_webservice" {
  network_security_group_id = oci_core_network_security_group.nsg_lb_edge.id
  direction                 = "EGRESS"
  protocol                  = "6"
  destination               = oci_core_network_security_group.nsg_webservice.id
  destination_type          = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = var.backend_port_web
      max = var.backend_port_web
    }
  }
}
# Caddy NSG: Allow Inbound HTTPS strictly from LB NSG
resource "oci_core_network_security_group_security_rule" "caddy_ingress_from_lb" {
  network_security_group_id = oci_core_network_security_group.nsg_webservice.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = oci_core_network_security_group.nsg_lb_edge.id
  source_type               = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = var.backend_port_web
      max = var.backend_port_web
    }
  }
}
# Allow all outbound traffic (required for apt updates, Let's Encrypt ACME, etc.)
resource "oci_core_network_security_group_security_rule" "egress_all" {
  network_security_group_id = oci_core_network_security_group.nsg_webservice.id
  direction                 = "EGRESS"
  protocol                  = "all"
  destination               = "0.0.0.0/0"
  destination_type          = "CIDR_BLOCK"
}


#----
###################################################################
# NEED ANY/ALL of these??? or taken care of above??????
###################################################################
#TH# Allow HTTP (TCP 80) from dummy CIDR
#THresource "oci_core_network_security_group_security_rule" "ingress_http" {
#TH  network_security_group_id = oci_core_network_security_group.nsg_webservice.id
#TH  direction                 = "INGRESS"
#TH  protocol                  = "6"
#TH  source                    = "103.90.50.2/32"              ################ CHANGE THSI TO LB only
#TH  source_type               = "CIDR_BLOCK"
#TH  tcp_options {
#TH    destination_port_range {
#TH      min = 80
#TH      max = 80
#TH    }
#TH  }
#TH}
#TH# Allow HTTPS (TCP 443) from dummy CIDR
#THresource "oci_core_network_security_group_security_rule" "ingress_https_tcp" {
#TH  network_security_group_id = oci_core_network_security_group.nsg_webservice.id
#TH  direction                 = "INGRESS"
#TH  protocol                  = "6"
#TH  source                    = "103.90.50.2/32"              ################ CHANGE THSI TO LB only
#TH  source_type               = "CIDR_BLOCK"
#TH  tcp_options {
#TH    destination_port_range {
#TH      min = 443
#TH      max = 443
#TH    }
#TH  }
#TH}
#TH# Allow HTTP/3 / QUIC (UDP 443) for Caddy from dummy CIDR
#THresource "oci_core_network_security_group_security_rule" "ingress_https_udp" {
#TH  network_security_group_id = oci_core_network_security_group.nsg_webservice.id
#TH  direction                 = "INGRESS"
#TH  protocol                  = "17" # UDP
#TH  source                    = "103.90.50.2/32"              ################ CHANGE THSI TO LB only
#TH  source_type               = "CIDR_BLOCK"
#TH  udp_options {
#TH    destination_port_range {
#TH      min = 443
#TH      max = 443
#TH    }
#TH  }
#TH}
###################################################################
###################################################################

# ########################################################################################################################
# RESERVED PUBLIC IP :   Reserved Public IPv4 (Persists across LB reboots/recreations)
# ########################################################################################################################
resource "oci_core_public_ip" "rip_lb" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  lifetime       = "RESERVED"
  display_name   = "rip-lb-delasoft"
  lifecycle {
    ignore_changes = [ private_ip_id ]
  }
}


# ########################################################################################################################
# The Edge Load Balancer
# ########################################################################################################################
# 4. load_balancer.tf (TLS 1.2/1.3, HTTP→HTTPS Redirect, Security Headers)
# Deploys a multi-AD high-availability Flexible Load Balancer into sn-dmzpublic-edgeweb (10.100.0.0/24) with:
# - TLS 1.2 & TLS 1.3 enforcement using OCI Certificates (? termination using oci-default-http2-ssl-cipher-suite-v1 ?).
# - Automatic HTTP (80) to HTTPS (443) 301 redirect using an oci_load_balancer_rule_set backed by an empty dummy
#   backend set (per Oracle's security best practice so HTTP never falls through to your app).
# - Strict response security headers (Strict-Transport-Security, X-Content-Type-Options, X-Frame-Options).
resource "oci_load_balancer_load_balancer" "lb_edge" {
  compartment_id             = local.compartments_by_name["cmp-dmzpublic"].id
  display_name               = "lb-edgeweb"
  shape                      = "flexible"
  subnet_ids                 = [local.sn-dmzpublic-edgeweb]
  is_private                 = false
  network_security_group_ids = [oci_core_network_security_group.nsg_lb_edge.id]
  shape_details {
    minimum_bandwidth_in_mbps = 10
    maximum_bandwidth_in_mbps = 100
  }
  reserved_ips {
    id = oci_core_public_ip.rip_lb.id
  }
}


# ########################################################################################################################
# LOADBALANCER CERTIFICATES
# ########################################################################################################################
resource "oci_load_balancer_certificate" "public_cert" {
  load_balancer_id   = oci_load_balancer_load_balancer.lb_edge.id
  certificate_name   = "delasoft-public-cert-${substr(sha256(data.oci_secrets_secretbundle.public_cert.secret_bundle_content[0].content), 0, 8)}"
  public_certificate = base64decode(data.oci_secrets_secretbundle.public_cert.secret_bundle_content[0].content)
  ca_certificate     = base64decode(data.oci_secrets_secretbundle.public_chain.secret_bundle_content[0].content)
  private_key        = base64decode(data.oci_secrets_secretbundle.public_privkey.secret_bundle_content[0].content)
  lifecycle {
    create_before_destroy = true
  }
}
resource "oci_load_balancer_certificate" "caddy_internal_ca" {
  load_balancer_id = oci_load_balancer_load_balancer.lb_edge.id
  certificate_name = "caddy-internal-root-ca-${substr(sha256(data.oci_secrets_secretbundle.caddy_ca.secret_bundle_content[0].content), 0, 8)}"
  ca_certificate   = base64decode(data.oci_secrets_secretbundle.caddy_ca.secret_bundle_content[0].content)
  lifecycle {
    create_before_destroy = true
  }
}

# Backend Set (OCI Native Encryption-in-Transit + HTTPS Health Check)
resource "oci_load_balancer_backend_set" "caddy_backend_set" {
  load_balancer_id = oci_load_balancer_load_balancer.lb_edge.id
  name             = "bes-caddy-https"
  policy           = "ROUND_ROBIN"
  health_checker {
    protocol          = "HTTP"
    port              = var.backend_port_web
    url_path          = "/health"
    return_code       = 200
    interval_ms       = 10000
    timeout_in_millis = 3000
    retries           = 3
  }
  ssl_configuration {
    certificate_name        = oci_load_balancer_certificate.caddy_internal_ca.certificate_name
    verify_peer_certificate = false
    verify_depth            = 1
    protocols               = ["TLSv1.2", "TLSv1.3"]
  }
}

# Register the Caddy Nodes ...
resource "oci_load_balancer_backend" "caddy_nodes" {
  for_each = toset(var.caddy_node_ips)
    load_balancer_id = oci_load_balancer_load_balancer.lb_edge.id
    backendset_name  = oci_load_balancer_backend_set.caddy_backend_set.name
    ip_address       = each.value
    port             = var.backend_port_web
    weight           = 1
}

#TH# Empty dummy backend set for HTTP port 80 (prevents accidental cleartext backend routing)
#THresource "oci_load_balancer_backend_set" "empty_redirect_bs" {
#TH  load_balancer_id = oci_load_balancer_load_balancer.lb_edge.id
#TH  name             = "bs-empty-http-redirect"
#TH  policy           = "ROUND_ROBIN"
#TH  health_checker {
#TH    protocol = "HTTP"
#TH    port     = 80
#TH    url_path = "/"
#TH  }
#TH}
#TH
#TH# Rule Set 1: Force 301 Redirect HTTP -> HTTPS
#THresource "oci_load_balancer_rule_set" "http_to_https_redirect" {
#TH  load_balancer_id = oci_load_balancer_load_balancer.lb_edge.id
#TH  name             = "rs_http_to_https_redirect"
#TH  items {
#TH    action        = "REDIRECT"
#TH    response_code = 301
#TH    conditions {
#TH      attribute_name  = "PATH"
#TH      attribute_value = "/"
#TH      operator        = "FORCE_LONGEST_PREFIX_MATCH"
#TH    }
#TH    redirect_uri {
#TH      protocol = "HTTPS"
#TH      host     = "{host}"
#TH      port     = 443
#TH      path     = "{path}"
#TH      query    = "{query}"
#TH    }
#TH  }
#TH}
#TH
#TH# Rule Set 2: Hardened Security Headers on HTTPS responses
#THresource "oci_load_balancer_rule_set" "security_headers" {
#TH  load_balancer_id = oci_load_balancer_load_balancer.lb_edge.id
#TH  name             = "rs_security_headers"
#TH  items {
#TH    action = "ADD_HTTP_RESPONSE_HEADER"
#TH    header = "Strict-Transport-Security"
#TH    value  = "max-age=31536000; includeSubDomains; preload"
#TH  }
#TH  items {
#TH    action = "ADD_HTTP_RESPONSE_HEADER"
#TH    header = "X-Content-Type-Options"
#TH    value  = "nosniff"
#TH  }
#TH  items {
#TH    action = "ADD_HTTP_RESPONSE_HEADER"
#TH    header = "X-Frame-Options"
#TH    value  = "DENY"
#TH  }
#TH}
#TH

# HTTPS Listener (Terminates Public TLS)
resource "oci_load_balancer_listener" "https_listener" {
  load_balancer_id         = oci_load_balancer_load_balancer.lb_edge.id
  name                     = "lsnr-https-dmzpublic"
  default_backend_set_name = oci_load_balancer_backend_set.caddy_backend_set.name
  port                     = 443
  protocol                 = "HTTP"
#TH  rule_set_names           = [oci_load_balancer_rule_set.security_headers.name]
#TH  connection_configuration {
#TH    idle_timeout_in_seconds = 60
#TH  }
  ssl_configuration {
    certificate_name        = oci_load_balancer_certificate.public_cert.certificate_name
    verify_peer_certificate = false
    cipher_suite_name       = "oci-modern-ssl-cipher-suite-v1"
    protocols               = ["TLSv1.2", "TLSv1.3"]
#TH    server_order_preference = "ENABLED"
  }
}


#TH# HTTP Listener (Port 80 -> 301 Redirect only)
#THresource "oci_load_balancer_listener" "http_listener" {
#TH  load_balancer_id         = oci_load_balancer_load_balancer.lb_edge.id
#TH  name                     = "listener-http-80-redirect"
#TH  default_backend_set_name = oci_load_balancer_backend_set.empty_redirect_bs.name
#TH  port                     = 80
#TH  protocol                 = "HTTP"
#TH  rule_set_names           = [oci_load_balancer_rule_set.http_to_https_redirect.name]
#TH}
#TH
#TH
#TH
#TH# ########################################################################################################################
#TH# The WAF
#TH# ########################################################################################################################
#TH5. waf.tf (Production WAF Policy & Firewall Attachment)
#TH
#THConfigures layered defense in cmp-dmzpublic:
#TH1. Network Address Lists: Separate lists for known bad IPs (blocked_cidrs) and trusted admin/corporate IPs (trusted_admin_cidrs).
#TH2. Access Control: Blocks untrusted IPs, restricts /admin and /metrics paths to trusted_admin_cidrs, and enforces geo-fencing (allowed_countries).
#TH3. Tiered Rate Limiting: Strict brute-force rate limit on authentication paths (/login, /auth, /api/token — 10 req/60s) plus a general flood limit across the site (300 req/60s).
#TH4. Request & Response Protection: Enables all latest OWASP request protection rules (data.oci_waf_protection_capabilities) plus response protection rules (to prevent stack traces/data leaks), starting in CHECK mode for safe production baselining before flipping protection_rule_action to "block403Action".
#THhcl
#THresource "oci_waf_network_address_list" "blocked_ips" {
#TH  compartment_id = local.compartments_by_name["cmp-dmzpublic"].id
#TH  display_name   = "nal-prod-blocked-ips"
#TH  type           = "ADDRESSES"
#TH  addresses      = var.blocked_cidrs
#TH}
#TH
#THresource "oci_waf_network_address_list" "trusted_admin_ips" {
#TH  compartment_id = local.compartments_by_name["cmp-dmzpublic"].id
#TH  display_name   = "nal-prod-trusted-admin-ips"
#TH  type           = "ADDRESSES"
#TH  addresses      = var.trusted_admin_cidrs
#TH}
#TH
#THdata "oci_waf_protection_capabilities" "owasp_request" {
#TH  compartment_id    = local.compartments_by_name["cmp-dmzpublic"].id
#TH  group_tag         = "OWASP"
#TH  is_latest_version = [true]
#TH  type              = "REQUEST_PROTECTION_CAPABILITY"
#TH}
#TH
#THdata "oci_waf_protection_capabilities" "owasp_response" {
#TH  compartment_id    = local.compartments_by_name["cmp-dmzpublic"].id
#TH  group_tag         = "OWASP"
#TH  is_latest_version = [true]
#TH  type              = "RESPONSE_PROTECTION_CAPABILITY"
#TH}
#TH

# OCI WAF Policy & Enforcement Point on Load Balancer
resource "oci_waf_web_app_firewall_policy" "delasoft" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  display_name   = "wafp-delasoft-dmzpublic"
  actions {
    name = "CheckResponseOnly"
    type = "CHECK"
  }
  actions {
    name = "default-allow"
    type = "ALLOW"
  }
  actions {
    name = "block403Action"
    type = "RETURN_HTTP_RESPONSE"
    code = 403
    body {
      type = "STATIC_TEXT"
      text = "{\"error\":\"Access denied by security policy\"}"
    }
    headers {
      name  = "Content-Type"
      value = "application/json"
    }
  }
  actions {
    name = "DummyMaintenancePage"
    type = "RETURN_HTTP_RESPONSE"
    code = 403
    headers {
      name  = "Content-Type"
      value = "text/html; charset=utf-8"
    }
    body {
      type = "STATIC_TEXT"
      text = <<-HTML
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="UTF-8">
          <title>Coming Soon</title>
          <style>
            body { font-family: sans-serif; text-align: center; padding-top: 15%; background: #f8fafc; color: #334155; }
          </style>
        </head>
        <body>
          <h1>Delasoft</h1>
          <p>Our website is currently undergoing scheduled maintenance. Please check back soon.</p>
        </body>
        </html>
      HTML
    }
  }
  actions {
    name = "rateLimit429Action"
    type = "RETURN_HTTP_RESPONSE"
    code = 429
    body {
      type = "STATIC_TEXT"
      text = "{\"error\":\"Too many requests. Please retry later.\"}"
    }
    headers {
      name  = "Content-Type"
      value = "application/json"
    }
    headers {
      name  = "Retry-After"
      value = "60"
    }
  }
  request_access_control {
    default_action_name = "default-allow"
    rules {
      name               = "AllowOnlyTestingIP"
      type               = "ACCESS_CONTROL"
      condition_language = "JMESPATH"
      condition          = "!contains(['103.90.50.2'], connection.source.address)"
      action_name        = "DummyMaintenancePage"
    }
  }
  request_rate_limiting {
    rules {
      name               = "auth-endpoint-brute-force-limit"
      type               = "REQUEST_RATE_LIMITING"
      action_name        = "rateLimit429Action"
      condition_language = "JMESPATH"
      condition          = "i_starts_with(http.request.url.path, '/login') || i_starts_with(http.request.url.path, '/auth') || i_starts_with(http.request.url.path, '/api/token')"
      configurations {
        period_in_seconds          = 60
        requests_limit             = 10
        action_duration_in_seconds = 600
      }
    }
    rules {
      name               = "global-flood-rate-limit"
      type               = "REQUEST_RATE_LIMITING"
      action_name        = "rateLimit429Action"
      condition_language = "JMESPATH"
      condition          = "i_starts_with(http.request.url.path, '/')"
      configurations {
        period_in_seconds          = 60
        requests_limit             = 300
        action_duration_in_seconds = 300
      }
    }
  }
  request_protection {
    rules {
      name        = "owasp-protection"
      type        = "PROTECTION"
      action_name = "block403Action"
      protection_capabilities {
        key     = "9420000" # SQL Injection protection capability
        version = 1
      }
      protection_capabilities {
        key     = "9410000" # XSS protection capability
        version = 1
      }
    }
  }
}

#TH ###################### REView and implement the below as needed ###############################
#TH  # 1. Request Access Control
#TH  request_access_control {
#TH    default_action_name = "default-allow"
#TH    rules {
#TH      name               = "deny-blocklisted-ips"
#TH      type               = "ACCESS_CONTROL"
#TH      action_name        = "block403Action"
#TH      condition_language = "JMESPATH"
#TH      condition          = "i_contains(connection.source.address, '${oci_waf_network_address_list.blocked_ips.id}')"
#TH    }
#TH    rules {
#TH      name               = "restrict-admin-paths-to-trusted-ips"
#TH      type               = "ACCESS_CONTROL"
#TH      action_name        = "block403Action"
#TH      condition_language = "JMESPATH"
#TH      condition          = "(i_starts_with(http.request.url.path, '/admin') || i_starts_with(http.request.url.path, '/metrics')) && !i_contains(connection.source.address, '${oci_waf_network_address_list.trusted_admin_ips.id}')"
#TH    }
#TH    rules {
#TH      name               = "enforce-geo-allowlist"
#TH      type               = "ACCESS_CONTROL"
#TH      action_name        = "block403Action"
#TH      condition_language = "JMESPATH"
#TH      condition          = "!i_contains(${jsonencode(var.allowed_countries)}, connection.source.geo.countryCode)"
#TH    }
#TH  }

###   data "oci_waf_protection_capabilities" "delasoft_outbound" {

#TH  # 3. Request Protection (OWASP CRS)
#TH  request_protection {
#TH    body_inspection_size_limit_in_bytes             = 16384
#TH    body_inspection_size_limit_exceeded_action_name = "block403Action"
#TH    rules {
#TH      name                       = "owasp-request-protections"
#TH      type                       = "PROTECTION"
#TH      action_name                = "CheckResponseOnly" # Change to "block403Action" after 48-72h of log tuning
#TH      is_body_inspection_enabled = true
#TH      dynamic "protection_capabilities" {
#TH        for_each = data.oci_waf_protection_capabilities.owasp_request.protection_capability_collection[0].items
#TH        content {
#TH          key     = protection_capabilities.value.key
#TH          version = protection_capabilities.value.version
#TH        }
#TH      }
#TH    }
#TH  }
#TH  # 4. Response Protection (Prevent error/stack-trace leakage)
#TH  response_protection {
#TH    rules {
#TH      name        = "owasp-response-protections"
#TH      type        = "PROTECTION"
#TH      action_name = "CheckResponseOnly" # Change to "block403Action" after tuning
#TH
#TH      dynamic "protection_capabilities" {
#TH        for_each = data.oci_waf_protection_capabilities.owasp_response.protection_capability_collection[0].items
#TH        content {
#TH          key     = protection_capabilities.value.key
#TH          version = protection_capabilities.value.version
#TH        }
#TH      }
#TH    }
#TH  }
#TH}

# Attach WAF Policy to Edge Load Balancer
resource "oci_waf_web_app_firewall" "delasoft" {
  compartment_id             = local.compartments_by_name["cmp-network"].id
  display_name               = "waf-lb-delasoft-dmzpublic"
  backend_type               = "LOAD_BALANCER"
  load_balancer_id           = oci_load_balancer_load_balancer.lb_edge.id
  web_app_firewall_policy_id = oci_waf_web_app_firewall_policy.delasoft.id
}


#TH# ########################################################################################################################
#TH# LOGGING
#TH# ########################################################################################################################
#TH6. logging_monitoring.tf (Centralized Logs in cmp-infra & Alarms)
#TH
#THPlaces all WAF and Load Balancer logs into cmp-infra with 90-day retention and creates an OCI Monitoring alarm if backend health drops or WAF blocks spike.
#THhcl
#THresource "oci_logging_log_group" "edge_security_logs" {
#TH  compartment_id = local.compartments_by_name["cmp-infra"].id
#TH  display_name   = "lg-prod-edge-security"
#TH  description    = "Centralized WAF and Edge Load Balancer logs"
#TH}
#TH
#THresource "oci_logging_log" "waf_events" {
#TH  display_name       = "log-prod-waf-events"
#TH  log_group_id       = oci_logging_log_group.edge_security_logs.id
#TH  log_type           = "SERVICE"
#TH  is_enabled         = true
#TH  retention_duration = 90
#TH
#TH  configuration {
#TH    compartment_id = local.compartments_by_name["cmp-dmzpublic"].id
#TH    source {
#TH      category    = "all"
#TH      resource    = oci_waf_web_app_firewall.delasoft.id
#TH      service     = "waf"
#TH      source_type = "OCISERVICE"
#TH    }
#TH  }
#TH}
#TH
#THresource "oci_logging_log" "lb_access_logs" {
#TH  display_name       = "log-prod-lb-access"
#TH  log_group_id       = oci_logging_log_group.edge_security_logs.id
#TH  log_type           = "SERVICE"
#TH  is_enabled         = true
#TH  retention_duration = 90
#TH
#TH  configuration {
#TH    compartment_id = local.compartments_by_name["cmp-dmzpublic"].id
#TH    source {
#TH      category    = "access"
#TH      resource    = oci_load_balancer_load_balancer.lb_edge.id
#TH      service     = "loadbalancer"
#TH      source_type = "OCISERVICE"
#TH    }
#TH  }
#TH}
#TH
#THresource "oci_logging_log" "lb_error_logs" {
#TH  display_name       = "log-prod-lb-error"
#TH  log_group_id       = oci_logging_log_group.edge_security_logs.id
#TH  log_type           = "SERVICE"
#TH  is_enabled         = true
#TH  retention_duration = 90
#TH
#TH  configuration {
#TH    compartment_id = local.compartments_by_name["cmp-dmzpublic"].id
#TH    source {
#TH      category    = "error"
#TH      resource    = oci_load_balancer_load_balancer.lb_edge.id
#TH      service     = "loadbalancer"
#TH      source_type = "OCISERVICE"
#TH    }
#TH  }
#TH}
#TH
#TH# Notification Topic & Alarm for Unhealthy Backends in cmp-infra
#THresource "oci_ons_notification_topic" "secops_alerts" {
#TH  compartment_id = local.compartments_by_name["cmp-infra"].id
#TH  name           = "topic-prod-edge-alerts"
#TH  description    = "Production alerts for Edge Load Balancer and WAF"
#TH}
#TH
#THresource "oci_monitoring_alarm" "unhealthy_backend_alarm" {
#TH  compartment_id        = local.compartments_by_name["cmp-infra"].id
#TH  display_name          = "alarm-prod-webservice-unhealthy-backends"
#TH  is_enabled            = true
#TH  metric_compartment_id = local.compartments_by_name["cmp-dmzpublic"].id
#TH  namespace             = "oci_lbaas"
#TH  query                 = "UnHealthyBackendServers[1m]{resourceId = \"${oci_load_balancer_load_balancer.lb_edge.id}\"}.max() > 0"
#TH  severity              = "CRITICAL"
#TH  destinations          = [oci_ons_notification_topic.secops_alerts.id]
#TH  pending_duration      = "PT2M"
#TH  body                  = "One or more backend servers in sn-dmzprivate-webservice failed health checks."
#TH}
#TH
#TH
#TH
#TH



# ###############################################################################################################################
# OUTPUT
# ###############################################################################################################################
# Exports the Load Balancer public IPs, backend NSG ID, and the sensitive PEM blocks for your backend web servers.
output "load_balancer_static_ipv4" {
  value = oci_core_public_ip.rip_lb.ip_address
}

#THoutput "lb_edge_public_ips" {
#TH  description = "Point your production DNS A records to these IPs"
#TH  value       = oci_load_balancer_load_balancer.lb_edge.ip_address_details[*].ip_address
#TH}
#THoutput "nsg_webservice_id" {
#TH  description = "Attach this NSG ID to your backend instances/VNICs in sn-dmzprivate-webservice"
#TH  value       = oci_core_network_security_group.nsg_webservice.id
#TH}
#THoutput "waf_policy_id" {
#TH  value = oci_waf_web_app_firewall_policy.delasoft.id
#TH}
#THoutput "secops_notification_topic_id" {
#TH  description = "Subscribe your email/PagerDuty/Slack webhook to this ONS topic"
#TH  value       = oci_ons_notification_topic.secops_alerts.id
#TH}
#THoutput "backend_server_certificate_pem" {
#TH  description = "Signed backend TLS certificate PEM (save as backend.crt on your web servers)"
#TH  value       = tls_locally_signed_cert.backend_cert.cert_pem
#TH  sensitive   = true
#TH}
#THoutput "backend_server_private_key_pem" {
#TH  description = "Backend TLS private key PEM (save as backend.key on your web servers)"
#TH  value       = tls_private_key.backend_key.private_key_pem
#TH  sensitive   = true
#TH}
#TH
