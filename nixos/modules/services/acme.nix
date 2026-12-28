{ config, lib, ... }:
{
  security.acme = {
    acceptTerms = true;
    defaults = {
      email = "blackhole@dora.im";
      dnsProvider = "cloudflare";
      environmentFile = config.sops.templates.acme-credentials.path;
      # server = "https://acme.zerossl.com/v2/DV90";
      # extraLegoFlags = config.sops.templates.acme-flag.path;
    };
  };
  security.acme.certs."main" = {
    domain = "*.dora.im";
    keyType = "EC384";
    # Keep the pre-accountKeyType NixOS ACME identity and persisted lego state.
    accountKeyType = "EC384";
    # extraDomainNames = ["dora.im"];
  };
  systemd.services.acme-order-renew-main.preStart = lib.mkBefore ''
    legacyCertificateDirectory=/var/lib/acme/.lego/main/d5e387f32ea6db3c27df
    if [ -s "$legacyCertificateDirectory/_.dora.im.crt" ] \
      && [ -s "$legacyCertificateDirectory/_.dora.im.key" ]; then
      for certificateFile in _.dora.im.crt _.dora.im.key _.dora.im.issuer.crt _.dora.im.json; do
        if [ ! -s "certificates/$certificateFile" ] && [ -s "$legacyCertificateDirectory/$certificateFile" ]; then
          cp -p -- "$legacyCertificateDirectory/$certificateFile" "certificates/$certificateFile"
        fi
      done
    fi
  '';
  sops.secrets = {
    "traefik/cloudflare_token" = {
      sopsFile = config.sops-file.namespace "traefik";
    };
    # "traefik/KID" = {};
    # "traefik/HMAC" = {};
  };
  sops.templates.acme-credentials = {
    owner = "acme";
    content = ''
      CLOUDFLARE_DNS_API_TOKEN=${config.sops.placeholder."traefik/cloudflare_token"}
    '';
  };
  # sops.templates.acme-flag.content = ''
  #   --eab
  #   --kid=${config.sops.placeholder."traefik/KID"}
  #   --hmac=${config.sops.placeholder."traefik/HMAC"}
  # '';
}
