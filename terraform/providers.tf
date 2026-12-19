terraform {
  backend "local" {
    path = "terraform.tfstate"
  }
  required_providers {
    sops = {
      source = "carlpett/sops"
    }
    cloudflare = {
      source = "cloudflare/cloudflare"
    }
    b2 = {
      source = "Backblaze/b2"
    }
    assert = {
      source = "bwoznicki/assert"
    }
    htpasswd = {
      source = "loafoe/htpasswd"
    }
    shell = {
      source = "linyinfeng/shell"
    }
    null = {
      source = "hashicorp/null"
    }
    # Keep the provider until the removed LiveKit DNS data source is applied out of state.
    dns = {
      source = "hashicorp/dns"
    }
    tls = {
      source = "hashicorp/tls"
    }
    # Media automation providers (devopsarr)
    # sonarr = {
    #   source = "devopsarr/sonarr"
    # }
    # radarr = {
    #   source = "devopsarr/radarr"
    # }
    # prowlarr = {
    #   source = "devopsarr/prowlarr"
    # }
  }
}
