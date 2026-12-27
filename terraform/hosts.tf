locals {
  hosts = {
    fra0 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "94.249.174.75"
        }
        aaaa = {
          proxied = false
          type    = "AAAA"
          value   = "2a0e:6a80:3:b60::"
        }
      }
      ddns_records = {}
      host_indices = [1]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    fra1 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "213.145.82.205"
        }
        aaaa = {
          proxied = false
          type    = "AAAA"
          value   = "2a12:6e40:eff7:36::a"
        }
      }
      ddns_records = {}
      host_indices = [10]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    tyo0 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "45.66.130.158"
        }
      }
      ddns_records = {}
      host_indices = [5]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    sjc0 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "45.143.130.230"
        }
        aaaa = {
          proxied = false
          type    = "AAAA"
          value   = "2604:a840:101:2d9::a"
        }
      }
      ddns_records = {}
      host_indices = [19]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    hkg5 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "216.23.94.148"
        }
        aaaa = {
          proxied = false
          type    = "AAAA"
          value   = "2401:2660:2:93::a"
        }
      }
      ddns_records = {}
      host_indices = [20]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    lax0 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "68.164.14.193"
        }
        aaaa = {
          proxied = false
          type    = "AAAA"
          value   = "2602:f32b:2:35ff:8941:ad70:d779:1d11"
        }
      }
      ddns_records = {}
      host_indices = [32]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    tyo1 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "13.141.79.159"
        }
        aaaa = {
          proxied = false
          type    = "AAAA"
          value   = "2a12:4041:7:1dd::a"
        }
      }
      ddns_records = {}
      host_indices = [21]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    hkg0 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "154.51.28.186"
        }
      }
      ddns_records = {}
      host_indices = [2]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    sjc2 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "204.202.1.141"
        }
      }
      ddns_records = {}
      host_indices = [18]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    # isk = {
    #   records = {}
    #   ddns_records = {
    #     a = {
    #       proxied = false
    #       type    = "A"
    #       value   = "127.0.0.1"
    #     }
    #     aaaa = {
    #       proxied = false
    #       type    = "AAAA"
    #       value   = "::1"
    #     }
    #   }
    #   host_indices = [8]
    #   endpoints_v4 = []
    #   endpoints_v6 = []
    # }
    surface = {
      records      = {}
      ddns_records = {}
      host_indices = [30]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    arx8 = {
      records = {}
      ddns_records = {
        a = {
          proxied = false
          type    = "A"
          value   = "127.0.0.1"
        }
        aaaa = {
          proxied = false
          type    = "AAAA"
          value   = "::1"
        }
      }
      host_indices = [31]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    cu = {
      records      = {}
      ddns_records = {}
      host_indices = [6]
      endpoints_v4 = []
      endpoints_v6 = []
    }
    # can0 = {
    #   records = {
    #     a = {
    #       proxied = false
    #       type    = "A"
    #       value   = "8.138.123.219"
    #     }
    #   }
    #   ddns_records = {}
    #   host_indices = [11]
    #   endpoints_v4 = []
    #   endpoints_v6 = []
    # }
    # can1 = {
    #   records      = {}
    #   ddns_records = {}
    #   host_indices = [12]
    #   endpoints_v4 = []
    #   endpoints_v6 = []
    # }
    # can2 = {
    #   records      = {}
    #   ddns_records = {}
    #   host_indices = [13]
    #   endpoints_v4 = []
    #   endpoints_v6 = []
    # }
    sjc1 = {
      records = {
        a = {
          proxied = false
          type    = "A"
          value   = "107.148.211.96"
        }
      }
      ddns_records = {}
      host_indices = [17]
      endpoints_v4 = []
      endpoints_v6 = []
    }
  }
}

locals {
  all_host_indices = flatten([for name, cfg in local.hosts : cfg.host_indices])
}

data "assert_test" "host_indices_collision" {
  test  = length(local.all_host_indices) == length(toset(local.all_host_indices))
  throw = "host indices collision"
}

module "hosts" {
  source = "./modules/host"

  for_each = {
    for index, host_name in keys(local.hosts) :
    host_name => merge(
      { index = index },
      local.hosts[host_name]
    )
  }

  name                       = each.key
  rustdesk_server_key        = each.key == "fra0" ? tls_private_key.rustdesk_server.private_key_pem : null
  rustdesk_api_jwt_key       = each.key == "fra0" ? random_password.rustdesk_api_jwt_key.result : null
  rustdesk_server_public_key = tls_private_key.rustdesk_server.public_key_openssh
  cloudflare_zone_id         = cloudflare_zone.im_dora.id
  cloudflare_zone_name       = cloudflare_zone.im_dora.name
  records                    = each.value.records
  ddns_records               = each.value.ddns_records
  host_indices               = each.value.host_indices
  dn42_v4_cidr               = var.dn42_v4_cidr
  dn42_v6_cidr               = var.dn42_v6_cidr
  endpoints_v4               = each.value.endpoints_v4
  endpoints_v6               = each.value.endpoints_v6
}

output "hosts" {
  value     = module.hosts
  sensitive = true
}
