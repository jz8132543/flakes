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
  rustic = ../nixos/modules/services/restic.nix;
  cases = {
    neither = evaluate [ ];
    mountOnly = evaluate [ mount ];
    mountTpsOverride = evaluate [
      mount
      { services.koofr.rcloneOptions.tpslimit = "20"; }
    ];
    rusticOnly = evaluate [
      rustic
      { services.rustic.backups.borgbase.paths = [ "/var/lib/test" ]; }
    ];
    both = evaluate [
      mount
      rustic
      { services.rustic.backups.borgbase.paths = [ "/var/lib/test" ]; }
    ];
    systemdSecrets = evaluate [
      mount
      { sops.useSystemdActivation = true; }
    ];
    disabledBackup = evaluate [
      rustic
      { services.rustic.backups = lib.mkForce { }; }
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
      && lib.elem "koofr-mount.service" service.requires
      && !(lib.elem "koofr-config.service" service.requires)
      && lib.elem "nextcloud-setup.service" service.requires
      && configurations.fra0.config.systemd.services.nextcloud-setup.serviceConfig.RemainAfterExit
      && lib.elem "::ffff:127.0.0.1" configurations.fra0.config.services.nextcloud.settings.trusted_proxies
      && lib.elem "koofr" configurations.fra0.config.users.users.nextcloud.extraGroups
      && configurations.fra0.config.services.nextcloud.datadir == "/var/lib/nextcloud"
      && lib.elem "koofr-mount.service" configurations.fra0.config.systemd.services.phpfpm-nextcloud.requires
      && lib.elem "koofr-mount.service" configurations.fra0.config.systemd.services.phpfpm-nextcloud.after
      && !(lib.hasInfix "webdav" service.description)
      && !(lib.any (credential: lib.hasPrefix "koofr-" credential) service.serviceConfig.LoadCredential);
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
      && !(cases.disabledBackup.systemd.services ? rustic-backups-koofr)
      && !(cases.mountOnly.services ? rustic && cases.mountOnly.services.rustic.backups ? koofr)
      && !(cases.rusticOnly.systemd.services ? koofr-mount)
      && !(
        cases.rusticOnly.users.users ? tippy
        && lib.elem "koofr" cases.rusticOnly.users.users.tippy.extraGroups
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
        direct = cases.rusticOnly;
        mounted = cases.both;
        directService = direct.systemd.services.rustic-backups-koofr;
        mountedService = mounted.systemd.services.rustic-backups-koofr;
        common =
          cfg:
          cfg.services.rustic.backups.koofr.timerConfig.OnCalendar == "05:00:00"
          && cfg.services.rustic.backups.koofr.timerConfig.Persistent
          && cfg.services.rustic.backups.koofr.forgetOptions == { }
          && !(lib.elem "koofr-mount.service" cfg.systemd.services.rustic-backups-koofr.bindsTo)
          && !(lib.elem "koofr-mount.service" cfg.systemd.services.rustic-backups-koofr.partOf);
      in
      common direct
      && common mounted
      && lib.hasPrefix "rclone:koofr:Services/restic/" direct.services.rustic.backups.koofr.repository
      && direct.services.rustic.backups.koofr.rcloneConfigFile == direct.services.koofr.configFile
      && direct.services.rustic.backups.koofr.rcloneOptions == direct.services.koofr.rcloneOptions
      && direct.services.rustic.backups.koofr.repositoryVersion == 2
      && direct.services.rustic.backups.koofr.runCheck
      && directService.environment.RCLONE_CONFIG == direct.services.koofr.configFile
      && directService.environment.RCLONE_DISABLE_HTTP2 == "true"
      && directService.environment.RCLONE_TPSLIMIT == "10"
      && directService.environment.RCLONE_TPSLIMIT_BURST == "1"
      && directService.environment.RCLONE_TRANSFERS == "4"
      && directService.environment.RCLONE_CHECKERS == "4"
      &&
        directService.environment.RUSTIC_PASSWORD_FILE == direct.services.rustic.backups.koofr.passwordFile
      && lib.elem pkgs.rustic configurations.fra0.config.environment.systemPackages
      && !(lib.any (
        package: lib.getName package == "restic"
      ) configurations.fra0.config.environment.systemPackages)
      && lib.hasPrefix "/mnt/koofr/Services/restic/" mounted.services.rustic.backups.koofr.repository
      && !(lib.any (name: lib.hasPrefix "RCLONE_" name) (builtins.attrNames mountedService.environment))
      && lib.hasInfix "/bin/rustic-backups-koofr" mountedService.serviceConfig.ExecStart;
    rusticTools =
      let
        packages = map lib.getName configurations.fra0.config.environment.systemPackages;
      in
      lib.all (name: lib.elem name packages) [
        "rustic-borgbase"
        "rustic-koofr"
        "rustic-restore"
        "rustic-restore-all"
        "rustic-restore-postgres"
        "rrustic"
      ]
      && (!configurations.fra0.config.services.mysql.enable || lib.elem "rustic-restore-mysql" packages)
      && !(lib.elem "restic-borgbase" packages)
      && !(lib.elem "restic-koofr" packages)
      && !(configurations.fra0.config.systemd.services ? restic-backups-borgbase)
      && !(configurations.fra0.config.systemd.services ? restic-backups-koofr);
    mountedBackup =
      lib.elem "koofr-mount.service" cases.both.systemd.services.rustic-backups-koofr.requires
      && lib.elem "koofr-mount.service" cases.both.systemd.services.rustic-backups-koofr.after;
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
    RUSTIC_KOOFR_SERVICE = cases.both.systemd.services.rustic-backups-koofr.serviceConfig.ExecStart;
    RUSTIC_BORGBASE_SERVICE =
      configurations.fra0.config.systemd.services.rustic-backups-borgbase.serviceConfig.ExecStart;
    evaluation = builtins.toJSON results;
  }
  ''
    python3 -B ${./koofr-credentials-test.py} -v
    python3 -B ${./nextcloud-koofr-test.py} -v
    grep -F -- '--init --set-version 2' "$RUSTIC_KOOFR_SERVICE"
    grep -F -- 'backup --init --set-version 2' "$RUSTIC_BORGBASE_SERVICE"
    grep -F -- 'run_rustic check' "$RUSTIC_KOOFR_SERVICE"
    printf '%s\n' "$evaluation" > "$out"
  ''
