{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.local-llm.workbench;
  system = pkgs.stdenv.hostPlatform.system;
  agents = inputs.jailed-agents.lib.${system};
  jailKey = "/run/pi/gateway-key";
  jailedPi = agents.makeJailedPi {
    name = "pi";
    pkg = pkgs.pi-coding-agent;
    extraJailOptions = [
      (agents.internals.jail.combinators.try-ro-bind config.sops.templates."pi/gateway-key".path jailKey)
    ];
    extraPkgs = with pkgs; [
      bashInteractive
      cargo
      coreutils
      diffutils
      direnv
      git
      go
      gopls
      nil
      nodejs
      procps
      python3
      pyright
      ripgrep
      rust-analyzer
      rustc
      typescript-language-server
      uv
      nix
      nixfmt
      statix
      deadnix
      nixd
      pandoc
      typst
      zig
      zls
    ];
    enableNix = true;
  };
  pi = pkgs.writeShellScriptBin "pi" ''
    if [[ . -ef / || . -ef ~ ]]; then
      cd /var/empty || exit 1
    fi
    exec ${jailedPi}/bin/pi "$@"
  '';
  paseoPackage = inputs.paseo.packages.${system}.default.overrideAttrs (old: {
    preBuild = (old.preBuild or "") + ''
      npm run postinstall
    '';
  });
in
{
  imports = [
    ../settings.nix
    inputs.paseo.nixosModules.default
  ];

  options.services.local-llm.workbench.enable = lib.mkEnableOption "general local AI agents";

  config = lib.mkIf cfg.enable {
    systemd.services.home-manager-tippy = {
      requires = [ "home-tippy-.pi.mount" ];
      after = [ "home-tippy-.pi.mount" ];
    };

    sops.secrets."openai_api_key" = { };

    sops.templates."pi/gateway-key" = {
      # The host Pi Web process and the jailed CLI share the same auth command.
      path = jailKey;
      owner = "tippy";
      group = "users";
      mode = "0400";
      content = config.sops.placeholder."openai_api_key";
    };

    sops.templates."hermes-provider.env" = {
      owner = "tippy";
      group = "users";
      mode = "0400";
      content = ''
        OPENAI_API_KEY=${config.sops.placeholder."openai_api_key"}
      '';
    };

    environment.systemPackages = [ pi ];

    # Tailscale is the only firewall interface allowed to reach this listener.
    services.paseo = {
      package = lib.mkForce paseoPackage;
      user = "tippy";
      group = "users";
      dataDir = "/var/lib/paseo";
      port = config.ports.paseo;
      listenAddress = "0.0.0.0";
      openFirewall = false;
      hostnames = [ "arx8.ts" ];
      relay.enable = true;
      inheritUserEnvironment = true;
      settings = {
        daemon.listen = "0.0.0.0:${toString config.ports.paseo}";
        features.webUi.enabled = true;
        agents.providers = {
          claude.enabled = false;
          codex.enabled = false;
          copilot.enabled = false;
          opencode.enabled = false;
          pi.enabled = true;
        };
      };
    };

    systemd.services.paseo = {
      after = [
        "home-manager-tippy.service"
        "home-tippy-.pi.mount"
      ];
      requires = [
        "home-manager-tippy.service"
        "home-tippy-.pi.mount"
      ];
      unitConfig.RequiresMountsFor = [ "/var/lib/paseo" ];
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ config.ports.paseo ];
  };
}
