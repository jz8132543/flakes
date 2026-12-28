# Parent-zone records and service ownership. Service/control data is exported
# from nixos/modules/services/cdn/settings.nix; edge state remains Nix-only.
locals {
  cdn_config               = jsondecode(file("${path.module}/cdn-generated.json"))
  cdn_control_nodes        = local.cdn_config.controlNodes
  cdn_services             = local.cdn_config.services
  cdn_origin_only_services = local.cdn_config.originOnlyServices
  cdn_hosts = {
    for name in setunion(toset(local.cdn_control_nodes), toset(values(local.cdn_services))) : name => {
      name = name
      ipv4 = local.hosts[name].records.a.value
      ipv6 = try(local.hosts[name].records.aaaa.value, null)
    }
  }
}

output "cdn_data" {
  description = "Public origin and authoritative DNS compatibility data for the CDN"
  value = {
    # Retain the existing output contract for the pre-cutover ATC deployment,
    # Nextcloud Talk and DN42. Pingap edges are not ATS cache nodes.
    controlDomain      = "ops.${cloudflare_zone.im_dora.name}"
    controlHost        = "ops.${cloudflare_zone.im_dora.name}"
    nsHost             = local.cdn_control_nodes[0]
    edgeNodes          = []
    edgeNodeNames      = []
    controlNodes       = [for name in local.cdn_control_nodes : local.cdn_hosts[name]]
    controlNodeNames   = local.cdn_control_nodes
    nsHosts            = local.cdn_control_nodes
    services           = local.cdn_services
    originNodes        = [for name in sort(distinct(values(local.cdn_services))) : local.cdn_hosts[name]]
    originOnlyServices = local.cdn_origin_only_services
  }
}

# Preserve the existing resource addresses and delegation. Health changes only
# affect the authoritative answers, never Cloudflare or Terraform state.
resource "cloudflare_dns_record" "cdn_ns" {
  for_each = toset(local.cdn_control_nodes)

  name    = "cdn.${cloudflare_zone.im_dora.name}"
  proxied = false
  ttl     = 3600
  type    = "NS"
  content = "${each.key}.${cloudflare_zone.im_dora.name}"
  zone_id = cloudflare_zone.im_dora.id
}

# Retire this name separately after the ATC rollback window closes.
resource "cloudflare_dns_record" "traffic_ops" {
  name    = "ops.${cloudflare_zone.im_dora.name}"
  proxied = false
  ttl     = 300
  type    = "CNAME"
  content = "${local.cdn_control_nodes[0]}.${cloudflare_zone.im_dora.name}"
  zone_id = cloudflare_zone.im_dora.id
}

resource "cloudflare_dns_record" "cdn_service_cname" {
  for_each = local.cdn_services

  name    = "${each.key}.${cloudflare_zone.im_dora.name}"
  proxied = false
  ttl     = 1
  type    = "CNAME"
  content = "${each.key}.cdn.${cloudflare_zone.im_dora.name}"
  zone_id = cloudflare_zone.im_dora.id
}
