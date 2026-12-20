{
  pkgs,
  inputs,
  configurations,
}:
let
  inherit (pkgs) lib;
  evaluate =
    modules:
    (inputs.nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        inputs.sops-nix.nixosModules.sops
        ({ lib, ... }: {
          config.sops.defaultSopsFile = ../secrets/common.yaml;
          config.sops.age.keyFile = "/unused-test-key";
          config.users.users.tippy = {
            isNormalUser = true;
            uid = 1000;
          };
          options.environment.global-persistence.directories = lib.mkOption {
            type = lib.types.listOf lib.types.anything;
            default = [ ];
          };
        })
      ]
      ++ modules;
    }).config;
  mount = ../nixos/modules/services/koofr/mount.nix;
  restic = ../nixos/modules/services/koofr/restic.nix;
  cases = {
    neither = evaluate [ ];
    mountOnly = evaluate [ mount ];
    mountTpsOverride = evaluate [
      mount
      { services.koofr.rcloneOptions.tpslimit = "20"; }
    ];
    resticOnly = evaluate [ restic ];
    both = evaluate [
      mount
      restic
    ];
    systemdSecrets = evaluate [
      mount
      { sops.useSystemdActivation = true; }
    ];
    disabledBackup = evaluate [
      restic
      { services.restic.backups = lib.mkForce { }; }
    ];
  };
  home = inputs.home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    extraSpecialArgs.inputs = inputs;
    extraSpecialArgs.osConfig.networking.domain = "example.invalid";
    modules = [
      inputs.sops-nix.homeManagerModules.sops
      ../home-manager/modules/desktop/zotero.nix
      {
        options.home.global-persistence.directories = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
      }
      {
        home.username = "test";
        home.homeDirectory = "/home/test";
        home.stateVersion = "26.05";
        sops.defaultSopsFile = ../secrets/common.yaml;
        sops.age.keyFile = "/unused-test-key";
      }
    ];
  };
  results = {
    nextcloud =
      let
        service = configurations.fra0.config.systemd.services.nextcloud-config-koofr;
      in
      service.serviceConfig.User == "nextcloud"
      && !(lib.elem "koofr-mount.service" service.requires)
      && !(lib.elem "koofr-config.service" service.requires)
      && lib.elem "nextcloud-setup.service" service.requires
      && lib.elem "secret_file:${configurations.fra0.config.services.nextcloud.secretFile}" service.serviceConfig.LoadCredential;
    secretOrdering =
      cases.mountOnly.systemd.services.koofr-config.requires == [ ]
      && cases.systemdSecrets.systemd.services ? sops-install-secrets
      && cases.systemdSecrets.systemd.services.koofr-config.requires == [ "sops-install-secrets.service" ]
      && cases.systemdSecrets.systemd.services.koofr-config.after == [ "sops-install-secrets.service" ];
    insecureExceptionsRemoved = lib.all (
      host: (host.config.nixpkgs.config.permittedInsecurePackages or [ ]) == [ ]
    ) (builtins.attrValues configurations);
    desktopPackages =
      lib.all
        (
          name:
          let
            packages = configurations.${name}.config.home-manager.users.tippy.home.packages;
            names = map lib.getName packages;
          in
          lib.elem "zotero-beta" names && !(lib.elem "zotero" names) && !(lib.elem "nheko" names)
        )
        [
          "arx8"
          "surface"
        ];
    isolated =
      !(cases.neither.systemd.services ? koofr-config)
      && !(cases.disabledBackup.systemd.services ? restic-backups-koofr)
      && !(cases.mountOnly.services.restic.backups ? koofr)
      && !(cases.resticOnly.systemd.services ? koofr-mount)
      && !(
        cases.resticOnly.users.users ? tippy
        && lib.elem "koofr" cases.resticOnly.users.users.tippy.extraGroups
      );
    mount =
      lib.all
        (
          cfg:
          cfg.systemd.services.koofr-mount.serviceConfig.User == "tippy"
          && lib.hasInfix "--vfs-cache-mode" cfg.systemd.services.koofr-mount.serviceConfig.ExecStart
          && lib.hasInfix "/mnt/koofr" cfg.systemd.services.koofr-mount.serviceConfig.ExecStart
          && lib.hasInfix "--disable-http2" cfg.systemd.services.koofr-mount.serviceConfig.ExecStart
          && lib.hasInfix "--tpslimit=10" cfg.systemd.services.koofr-mount.serviceConfig.ExecStart
          && lib.hasInfix "--tpslimit-burst=1" cfg.systemd.services.koofr-mount.serviceConfig.ExecStart
          && lib.hasInfix "--transfers=4" cfg.systemd.services.koofr-mount.serviceConfig.ExecStart
          && lib.hasInfix "--checkers=4" cfg.systemd.services.koofr-mount.serviceConfig.ExecStart
          && lib.elem "/var/lib/koofr-vfs" cfg.environment.global-persistence.directories
          && lib.elem "koofr-config.service" cfg.systemd.services.koofr-mount.requires
        )
        [
          cases.mountOnly
          cases.both
        ];
    mountTpsOverride =
      let
        execStart = cases.mountTpsOverride.systemd.services.koofr-mount.serviceConfig.ExecStart;
      in
      lib.hasInfix "--tpslimit=20" execStart
      && lib.hasInfix "--disable-http2" execStart
      && lib.hasInfix "--tpslimit-burst=1" execStart
      && lib.hasInfix "--transfers=4" execStart
      && lib.hasInfix "--checkers=4" execStart;
    backup =
      let
        direct = cases.resticOnly;
        mounted = cases.both;
        directRcloneArgs = builtins.head (
          lib.filter (
            option: lib.hasPrefix "rclone.args=" option
          ) direct.services.restic.backups.koofr.extraOptions
        );
        directExecStart = builtins.toJSON direct.systemd.services.restic-backups-koofr.serviceConfig.ExecStart;
        common =
          cfg:
          cfg.services.restic.backups.koofr.timerConfig == null
          && cfg.services.restic.backups.koofr.pruneOpts == [ ]
          && !(lib.elem "koofr-mount.service" cfg.systemd.services.restic-backups-koofr.bindsTo)
          && !(lib.elem "koofr-mount.service" cfg.systemd.services.restic-backups-koofr.partOf);
      in
      common direct
      && common mounted
      && lib.hasPrefix "rclone:koofr:Services/restic/" direct.services.restic.backups.koofr.repository
      && direct.services.restic.backups.koofr.rcloneConfigFile == direct.services.koofr.configFile
      && lib.elem "rclone.connections=4" direct.services.restic.backups.koofr.extraOptions
      && lib.hasInfix "serve restic --stdio --b2-hard-delete" directRcloneArgs
      && lib.hasInfix "--disable-http2" directRcloneArgs
      && lib.hasInfix "--tpslimit=10" directRcloneArgs
      && lib.hasInfix "--tpslimit-burst=1" directRcloneArgs
      && lib.hasInfix "--transfers=4" directRcloneArgs
      && lib.hasInfix "--checkers=4" directRcloneArgs
      && lib.hasInfix "rclone.args=" directExecStart
      && lib.hasInfix "serve restic --stdio --b2-hard-delete" directExecStart
      && lib.hasInfix "--disable-http2" directExecStart
      && lib.hasInfix "--tpslimit=10" directExecStart
      && lib.hasInfix "--tpslimit-burst=1" directExecStart
      && lib.hasInfix "--transfers=4" directExecStart
      && lib.hasInfix "--checkers=4" directExecStart
      &&
        direct.systemd.services.restic-backups-koofr.environment.RCLONE_CONFIG
        == direct.services.koofr.configFile
      && !(direct.systemd.services.restic-backups-koofr.environment ? RCLONE_DISABLE_HTTP2)
      && !(direct.systemd.services.restic-backups-koofr.environment ? RCLONE_TPSLIMIT)
      && !(direct.systemd.services.restic-backups-koofr.environment ? RCLONE_TPSLIMIT_BURST)
      && !(direct.systemd.services.restic-backups-koofr.environment ? RCLONE_TRANSFERS)
      && !(direct.systemd.services.restic-backups-koofr.environment ? RCLONE_CHECKERS)
      && lib.hasPrefix "/mnt/koofr/Services/restic/" mounted.services.restic.backups.koofr.repository
      && !(lib.any (name: lib.hasPrefix "RCLONE_" name) (
        builtins.attrNames mounted.systemd.services.restic-backups-koofr.environment
      ))
      && !(lib.elem "rclone.connections=4" mounted.services.restic.backups.koofr.extraOptions);
    mountedBackup =
      lib.elem "koofr-mount.service" cases.both.systemd.services.restic-backups-koofr.requires
      && lib.elem "koofr-mount.service" cases.both.systemd.services.restic-backups-koofr.after;
    immichDirectory =
      let
        script = configurations.fra0.config.systemd.services.koofr-immich-directory.script;
      in
      lib.hasInfix "/mnt/koofr/Services/immich/library" script
      && lib.hasInfix "/mnt/koofr/immich/library" script
      && lib.hasInfix "mv \"$oldRemote\" \"$remote\"" script
      && lib.hasInfix "Refusing to merge existing Immich directories" script;
    secrets =
      cases.both.sops.secrets."koofr/password".mode == "0400"
      && configurations.fra0.config.sops.secrets."koofr/nextcloud_webdav_app_password".mode == "0400"
      && lib.any (
        credential: lib.hasPrefix "koofr-webdav-app-password:" credential
      ) configurations.fra0.config.systemd.services.nextcloud-config-koofr.serviceConfig.LoadCredential
      && cases.both.systemd.services.koofr-config.serviceConfig.PrivateNetwork;
    zotero =
      let
        cfg = home.config;
      in
      !(cfg.sops.templates ? zotero-logins)
      &&
        lib.elem inputs.zotero-pkg.packages.${pkgs.stdenv.hostPlatform.system}.zotero-beta
          cfg.home.packages
      && !(cfg.systemd.user.services ? koofr-mount)
      && !cfg.programs.rclone.enable
      && lib.hasInfix ''"app.koofr.net/dav/Koofr"'' cfg.sops.templates.zotero-user-prefs.content
      && lib.hasInfix ''"webdav"'' cfg.sops.templates.zotero-user-prefs.content
      && !(lib.hasInfix "/mnt/koofr" cfg.sops.templates.zotero-user-prefs.content)
      && !(lib.hasInfix "Storage/Papers" cfg.sops.templates.zotero-user-prefs.content)
      && !(lib.hasInfix "user_pref(\"extensions.zotero.baseAttachmentPath\"" cfg.sops.templates.zotero-user-prefs.content)
      && lib.hasInfix ''user_pref("extensions.update.enabled", true)'' cfg.sops.templates.zotero-user-prefs.content
      && lib.hasInfix ''user_pref("extensions.update.autoUpdateDefault", true)'' cfg.sops.templates.zotero-user-prefs.content
      && !(cfg.home.file ? ".zotero/zotero/default/extensions/better-bibtex@iris-advies.com.xpi")
      && !(cfg.home.file ? ".zotero/zotero/default/extensions/zoterogpt@polygon.org.xpi")
      &&
        lib.hasInfix "controller.setPassword(password)"
          cfg.xdg.dataFile."zotero/koofr-credentials.js".text;
  };
in
assert lib.assertMsg (lib.all (value: value) (builtins.attrValues results)) (
  builtins.toJSON results
);
pkgs.runCommand "koofr-test"
  {
    nativeBuildInputs = [ pkgs.python3 ];
    KOOFR_RENDERER = ../nixos/modules/services/koofr/scripts/render-config.py;
    NEXTCLOUD_KOOFR = ../nixos/modules/nextcloud/scripts/configure-koofr.py;
    RCLONE = lib.getExe pkgs.rclone;
    evaluation = builtins.toJSON results;
  }
  ''
    python3 -B ${./koofr-credentials-test.py} -v
    python3 -B ${./nextcloud-koofr-test.py} -v
    printf '%s\n' "$evaluation" > "$out"
  ''
