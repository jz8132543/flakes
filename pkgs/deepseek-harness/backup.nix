{
  pkgs,
  repository,
  passwordFile,
}:
{
  snapshot = pkgs.writeShellApplication {
    name = "dsh-sqlite-snapshot";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.python3
    ];
    text = builtins.readFile ./scripts/snapshot-sqlite.sh;
  };

  restore = pkgs.writeShellApplication {
    name = "dsh-restore";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.restic
      pkgs.sqlite
    ];
    text = ''
      export DSH_RESTIC_REPOSITORY=${pkgs.lib.escapeShellArg repository}
      export DSH_RESTIC_PASSWORD_FILE=${pkgs.lib.escapeShellArg passwordFile}
      ${builtins.readFile ./scripts/restore.sh}
    '';
  };
}
