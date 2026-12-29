{
  config,
  lib,
  fra0Pkgs,
  ...
}:
{
  host-inventory-test =
    let
      inherit (config.flake)
        hostNames
        nixosConfigurations
        colmenaHive
        homeConfigurations
        hydraJobs
        ;
      checkHost =
        name:
        let
          host = nixosConfigurations.${name};
          inherit (host.pkgs.stdenv.hostPlatform) system;
        in
        host.config.networking.hostName == name
        && hydraJobs.${system} ? "nixos/${name}"
        && builtins.pathExists ../../nixos/hosts/${name}/default.nix;
      checkHome =
        name: home:
        lib.hasPrefix "${home.config.home.username}@" name
        && !home.config.home.global-persistence.enabled
        && lib.isDerivation home.activationPackage;
    in
    assert hostNames != [ ];
    assert hostNames == builtins.attrNames nixosConfigurations;
    assert hostNames == builtins.attrNames colmenaHive.nodes;
    assert lib.all checkHost hostNames;
    assert lib.all (name: checkHome name homeConfigurations.${name}) [
      "tippy@localhost"
      "tippy@shg0"
    ];
    assert homeConfigurations."tippy@shg0".config.services.derp.hostname == "shg0.dora.im";
    fra0Pkgs.writeText "host-inventory-test" (builtins.toJSON hostNames);

  reims-persistence-test =
    let
      host = config.flake.nixosConfigurations.arx8;
      persistence = host.config.environment.persistence.main;
      vmService = host.config.systemd.user.services.macos-kvm;
      trayService = host.config.systemd.user.services.macos-kvm-tray;
      directories = map (entry: entry.directory) persistence.users.tippy.directories;
    in
    assert host.config.macos-kvm.enable;
    assert !host.config.macos-kvm.autostart;
    assert vmService.wantedBy == [ ];
    assert vmService.serviceConfig.ExecStart == "${host.config.system.path}/bin/macos-kvm ensure";
    assert trayService.wantedBy == [ "graphical-session.target" ];
    assert persistence.enable;
    assert lib.all (path: lib.elem path directories) [
      ".config/reims-ctl"
      ".local/share/reims-ctl"
    ];
    host.pkgs.runCommand "reims-persistence-test" { } ''
      touch "$out"
    '';

  arx8-kernel-test =
    let
      host = config.flake.nixosConfigurations.arx8;
      kernel = host.config.boot.kernelPackages.kernel;
      cacheableKernel = host.pkgs.linuxPackages_latest.kernel;
    in
    assert lib.assertMsg (
      kernel.drvPath == cacheableKernel.drvPath
    ) "arx8 must use the cacheable NixOS kernel so NVIDIA modules can substitute";
    assert host.config.hardware.nvidia.open;
    host.pkgs.runCommand "arx8-kernel-test"
      {
        nativeBuildInputs = [ host.pkgs.kmod ];
        moduleTree = host.config.system.modulesTree;
        release = kernel.modDirVersion;
      }
      ''
        for module in nvidia nvidia_drm nvidia_modeset nvidia_uvm legion_laptop v4l2loopback; do
          vermagic=$(modinfo -b "$moduleTree" -k "$release" -F vermagic "$module")
          test "''${vermagic%% *}" = "$release"
        done
        test "$(modinfo -b "$moduleTree" -k "$release" -F license nvidia)" = "Dual MIT/GPL"
        touch "$out"
      '';

  gpu-storage-config-test =
    fra0Pkgs.runCommand "gpu-storage-config-test"
      {
        result = builtins.toJSON (
          import ../gpu-storage-config-test.nix {
            inherit lib;
            configurations = config.flake.nixosConfigurations;
          }
        );
      }
      ''
        printf '%s\n' "$result" > "$out"
      '';

  waydroid-config-test = import ../waydroid-config-test.nix {
    pkgs = config.flake.nixosConfigurations.arx8.pkgs;
    configurations = config.flake.nixosConfigurations;
  };

  anti-balloon-userspace-test = config.flake.nixosConfigurations.sjc2.pkgs.testers.runNixOSTest {
    name = "anti-balloon-userspace-pool-limit";
    nodes.machine = {
      imports = [ ../../nixos/modules/optimize/anti-balloon.nix ];
      virtualisation.memorySize = 768;
      services.anti-balloon = {
        interval = "1s";
        maxPoolMB = 32;
        safetyMarginMB = 64;
      };
    };
    testScript = ''
      start_all()
      machine.wait_for_unit("multi-user.target")
      machine.wait_for_unit("anti-balloon.service")

      journal = "journalctl -u anti-balloon -b --no-pager"
      machine.wait_until_succeeds(journal + " | grep -F 'virtual pool limit=32 MB'")
      machine.wait_until_succeeds(journal + " | grep -F 'allocated block 1 (32 MB'")
      machine.wait_until_succeeds(journal + " | grep -F 'virtual pool limit reached (32 MB)'")

      machine.succeed("sleep 4")
      machine.succeed("test $(" + journal + " | grep -c 'allocated block') -eq 1")
      machine.succeed(journal + " | grep -F 'total_held=32 MB'")

      machine.succeed("systemctl stop anti-balloon")
      machine.wait_until_succeeds("! systemctl is-active anti-balloon")
    '';
  };

  komari-agent-startup-test =
    let
      pkgs = config.flake.nixosConfigurations.arx8.pkgs;
      fakeAgent = pkgs.writeShellScriptBin "komari-agent" ''
        set -euo pipefail
        [[ " $* " == *" --disable-web-ssh "* ]]
        [[ " $* " == *" --disable-auto-update "* ]]
        config="$(dirname "$0")/auto-discovery.json"
        if [[ -f "$config" ]]; then
          test "$(<"$config")" = test-registration
        else
          printf '%s\n' test-registration > "$config"
        fi
      '';
      module = import ../../nixos/modules/services/komari/agent.nix {
        inherit lib;
        pkgs = pkgs // {
          komari-agent = fakeAgent;
        };
        config = {
          services.komariAgent = {
            endpoint = "http://unused.invalid";
            reportInterval = 15;
          };
          sops-file.get = _: "/unused";
          sops.secrets."komari/agent-auto-discovery-key".path = "/unused";
        };
      };
      start = module.config.systemd.services.komari-agent.serviceConfig.ExecStart;
      agent = config.flake.nixosConfigurations.fra0.config.systemd.services.komari-agent.serviceConfig;
      routeProbe =
        config.flake.nixosConfigurations.fra0.config.systemd.services.transit-route-probe.serviceConfig;
    in
    assert pkgs.komari-agent.version == "1.7.0";
    assert lib.all
      (
        host:
        builtins.hasAttr "komari-agent" config.flake.nixosConfigurations.${host}.config.systemd.services
      )
      [
        "cu"
        "fra0"
        "fra1"
        "hkg0"
        "hkg5"
        "lax0"
        "sjc0"
        "sjc1"
        "sjc2"
        "tyo0"
        "tyo1"
      ];
    assert lib.all
      (
        host:
        !(builtins.hasAttr "komari-agent" config.flake.nixosConfigurations.${host}.config.systemd.services)
      )
      [
        "arx8"
        "surface"
      ];
    assert lib.all
      (
        host:
        builtins.hasAttr "transit-route-probe"
          config.flake.nixosConfigurations.${host}.config.systemd.services
      )
      [
        "cu"
        "fra0"
        "fra1"
        "hkg0"
        "hkg5"
        "lax0"
        "sjc0"
        "sjc1"
        "sjc2"
        "tyo0"
        "tyo1"
      ];
    assert lib.all
      (
        host:
        !(builtins.hasAttr "transit-route-probe"
          config.flake.nixosConfigurations.${host}.config.systemd.services
        )
      )
      [
        "arx8"
        "surface"
      ];
    assert agent.DynamicUser && agent.NoNewPrivileges;
    assert agent.AmbientCapabilities == [ "CAP_NET_RAW" ];
    assert agent.CapabilityBoundingSet == agent.AmbientCapabilities;
    assert
      agent.PrivateDevices
      && agent.ProtectSystem == "strict"
      && agent.ProtectHome
      && agent.ProtectProc == "invisible";
    assert
      agent.ProtectClock
      && agent.ProtectControlGroups
      && agent.ProtectHostname
      && agent.ProtectKernelLogs
      && agent.ProtectKernelModules
      && agent.ProtectKernelTunables;
    assert
      agent.RestrictNamespaces
      && agent.RestrictRealtime
      && agent.RestrictSUIDSGID
      && agent.LockPersonality
      && agent.MemoryDenyWriteExecute;
    assert lib.elem "AF_INET" agent.RestrictAddressFamilies;
    assert lib.elem "AF_INET6" agent.RestrictAddressFamilies;
    assert lib.elem "AF_NETLINK" agent.RestrictAddressFamilies;
    assert !(lib.elem "AF_PACKET" agent.RestrictAddressFamilies);
    assert routeProbe.User == "transit-route-probe" && routeProbe.Group == "transit-route-probe";
    assert routeProbe.NoNewPrivileges && routeProbe.PrivateDevices;
    assert routeProbe.AmbientCapabilities == [ "CAP_NET_RAW" ];
    assert routeProbe.CapabilityBoundingSet == routeProbe.AmbientCapabilities;
    assert
      routeProbe.RestrictAddressFamilies == [
        "AF_INET"
        "AF_INET6"
      ];
    assert
      builtins.head config.flake.nixosConfigurations.fra0.config.systemd.services.transit-route-probe.path
      == config.flake.nixosConfigurations.fra0.pkgs.traceroute;
    pkgs.runCommand "komari-agent-startup-test" { } ''
      export RUNTIME_DIRECTORY="$TMPDIR/runtime"
      export STATE_DIRECTORY="$TMPDIR/state"
      export CREDENTIALS_DIRECTORY="$TMPDIR/credentials"
      mkdir -m700 "$RUNTIME_DIRECTORY" "$STATE_DIRECTORY" "$CREDENTIALS_DIRECTORY"
      printf '%s\n' test-key > "$CREDENTIALS_DIRECTORY/agent-auto-discovery-key"
      umask 0077
      ${start}
      test -L "$RUNTIME_DIRECTORY/auto-discovery.json"
      test -s "$STATE_DIRECTORY/auto-discovery.json"
      test "$(stat -c %a "$STATE_DIRECTORY/auto-discovery.json")" = 600
      before="$(stat -c '%i:%Y:%Z' "$STATE_DIRECTORY/auto-discovery.json")"
      rm -r "$RUNTIME_DIRECTORY"
      mkdir -m700 "$RUNTIME_DIRECTORY"
      ${start}
      test "$before" = "$(stat -c '%i:%Y:%Z' "$STATE_DIRECTORY/auto-discovery.json")"
      : > "$CREDENTIALS_DIRECTORY/agent-auto-discovery-key"
      if ${start}; then
        echo 'Empty credentials must fail startup' >&2
        exit 1
      fi
      touch "$out"
    '';
}
