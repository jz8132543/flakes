{
  config,
  pkgs,
  ...
}:
{
  home.file.".ssh/id_ed25519.pub" = {
    source = pkgs.writeText "pub" config.lib.self.data.ssh.i;
    force = true;
  };

  home.global-persistence.directories = [
    ".cache/nix"
    ".gemini"
    ".android"
    ".config/reims-ctl"
    ".local/share/reims-ctl"
  ];
  home.sessionVariables.KILO_SESSION_RETRY_LIMIT = "999999";

  home.packages = with pkgs; [
    duf
    sops
    home-manager
  ];
}
