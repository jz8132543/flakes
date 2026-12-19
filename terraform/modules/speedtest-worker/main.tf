terraform {
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = ">= 5.16.0"
    }
  }
}

variable "account_id" {
  type      = string
  sensitive = true
}

variable "zone_id" {
  type = string
}

variable "hostname" {
  type = string
}

variable "hostnames" {
  type        = set(string)
  description = "Additional exact Worker Custom Domains whose certificates cover the REALITY SNI aliases."
  default     = []
}

resource "cloudflare_workers_script" "this" {
  account_id         = var.account_id
  script_name        = "speedtest-dora-im"
  main_module        = "worker.mjs"
  content_file       = "${path.module}/worker.mjs"
  content_sha256     = filesha256("${path.module}/worker.mjs")
  compatibility_date = "2026-11-17"
  usage_model        = "standard"

  observability = {
    enabled = false
  }
}

# Custom Domains provision their own DNS record and edge certificate.
resource "cloudflare_workers_custom_domain" "this" {
  account_id = var.account_id
  hostname   = var.hostname
  service    = cloudflare_workers_script.this.script_name
  zone_id    = var.zone_id
}

resource "cloudflare_workers_custom_domain" "aliases" {
  for_each = var.hostnames

  account_id = var.account_id
  hostname   = each.value
  service    = cloudflare_workers_script.this.script_name
  zone_id    = var.zone_id
}

# Workers Custom Domains are exact-host only. A proxied wildcard record plus a
# Worker Route handles arbitrary HTTP subdomains; exact SNI names above also
# receive dedicated edge certificates for the REALITY camouflage hostnames.
resource "cloudflare_dns_record" "wildcard" {
  zone_id = var.zone_id
  name    = "*.${var.hostname}"
  type    = "A"
  content = "192.0.2.1"
  proxied = true
  ttl     = 1
}

resource "cloudflare_workers_route" "wildcard" {
  zone_id = var.zone_id
  pattern = "*.${var.hostname}/*"
  script  = cloudflare_workers_script.this.script_name

  depends_on = [cloudflare_dns_record.wildcard]
}

output "url" {
  value = "https://${var.hostname}"
}

output "script_name" {
  value = cloudflare_workers_script.this.script_name
}
