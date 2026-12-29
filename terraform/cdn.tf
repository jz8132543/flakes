# The delegated child zone serves a weighted, health-checked pool. Keep the
# for_each address on the NS record to preserve its existing Terraform state.
resource "cloudflare_dns_record" "cdn_ns" {
  for_each = toset(["fra0"])

  name    = "cdn.${cloudflare_zone.im_dora.name}"
  proxied = false
  ttl     = 3600
  type    = "NS"
  content = "${each.key}.${cloudflare_zone.im_dora.name}"
  zone_id = cloudflare_zone.im_dora.id
}

resource "cloudflare_dns_record" "cdn_wildcard" {
  name    = "*.${cloudflare_zone.im_dora.name}"
  proxied = false
  ttl     = 1
  type    = "CNAME"
  content = "pool.cdn.${cloudflare_zone.im_dora.name}"
  zone_id = cloudflare_zone.im_dora.id
}

moved {
  from = cloudflare_dns_record.cdn_service_cname["chat"]
  to   = cloudflare_dns_record.general_cname["chat"]
}
