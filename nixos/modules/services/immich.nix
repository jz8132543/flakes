{
  config,
  lib,
  pkgs,
  ...
}:
let
  mediaLocation = "/var/lib/immich";
in
{
  services.immich = {
    enable = true;
    inherit mediaLocation;
    host = "127.0.0.1";
    openFirewall = false;
    database = {
      enable = true;
      createDB = true;
      host = "/run/postgresql";
    };
    redis.enable = true;
    settings = {
      server.externalDomain = "https://photos.dora.im";
      newVersionCheck.enabled = false;
      machineLearning.enabled = true;
      image = {
        preview = {
          size = 720;
          quality = 75;
        };
        thumbnail = {
          size = 250;
          quality = 80;
        };
      };
      ffmpeg.transcode = "required";
      oauth = {
        enabled = true;
        autoLaunch = false;
        autoRegister = false;
        buttonText = "使用 Keycloak 登录";
        clientId = "immich";
        clientSecret._secret = config.sops.secrets."immich/oidc_client_secret".path;
        issuerUrl = "https://sso.dora.im/realms/users";
        scope = "openid profile email";
        accountManagementUrl = "https://sso.dora.im/realms/users/account";
      };
    };
    machine-learning = {
      enable = true;
      environment.MACHINE_LEARNING_WORKERS = "1";
    };
  };

  users.users.immich.extraGroups = [ "koofr" ];
  sops.secrets."immich/oidc_client_secret" = {
    restartUnits = [ "immich-server.service" ];
  };
  services.postgresql.extensions = lib.mkForce (
    ps: with ps; [
      pgvector
      pg_search
      vectorchord
    ]
  );
  systemd.tmpfiles.rules = [
    "d ${mediaLocation} 0700 immich immich -"
  ];
  environment.global-persistence.directories = [
    mediaLocation
    "/var/cache/immich"
  ];

  systemd.services.immich-server.serviceConfig.StateDirectoryMode = "0700";

  systemd.services.koofr-immich-directory = {
    description = "Migrate and ensure the Immich directory on Koofr";
    requires = [ "koofr-mount.service" ];
    after = [ "koofr-mount.service" ];
    before = [ "immich-server.service" ];
    path = [ pkgs.coreutils ];
    script = ''
      set -eu
      oldRemote="/mnt/koofr/immich/library"
      remote="/mnt/koofr/Services/immich/library"
      local="${mediaLocation}/library"

      mkdir -p "$(dirname "$remote")"
      if [ -e "$oldRemote" ] || [ -L "$oldRemote" ]; then
        if [ -e "$remote" ] || [ -L "$remote" ]; then
          echo "Refusing to merge existing Immich directories: $oldRemote and $remote" >&2
          exit 1
        fi
        mv "$oldRemote" "$remote"
      fi
      mkdir -p "$remote"
      rmdir /mnt/koofr/immich 2>/dev/null || true

      install -d -o immich -g immich -m 0700 "${mediaLocation}"
      if [ -e "$local" ] || [ -L "$local" ]; then
        current="$(readlink "$local" || true)"
        if [ "$current" = "$oldRemote" ]; then
          rm "$local"
        elif [ "$current" != "$remote" ]; then
          echo "Refusing to replace existing Immich library path: $local" >&2
          exit 1
        fi
      fi
      if [ ! -L "$local" ]; then
        ln -s "$remote" "$local"
      fi
    '';
    serviceConfig = {
      Type = "oneshot";
      User = "root";
      UMask = "0077";
      RemainAfterExit = true;
    };
  };

  systemd.services.immich-server = {
    requires = [ "koofr-immich-directory.service" ];
    after = [ "koofr-immich-directory.service" ];
    serviceConfig = {
      SupplementaryGroups = [ "koofr" ];
    };
  };

  systemd.services.immich-machine-learning.serviceConfig.MemoryMax = "3G";

  services.traefik.proxies.immich = {
    rule = "Host(`photos.dora.im`)";
    target = "http://127.0.0.1:${toString config.services.immich.port}";
    homepage = {
      title = "Immich";
      category = "Media";
      icon = "immich.png";
      description = "Photo and video backup";
    };
  };
}
