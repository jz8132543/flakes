{
  config,
  pkgs,
  ...
}:
let
  name = "tippy";
  homeDirectory = "/home/${name}";
  publicKey = pkgs.writeText "tippy-ssh-pub" config.lib.self.data.ssh.i;
in
{
  users.mutableUsers = true;
  users.users.${name} = {
    isNormalUser = true;
    uid = config.ids.uids.${name};
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [ config.lib.self.data.ssh.i ];
  };

  security.sudo.wheelNeedsPassword = false;

  sops.secrets."ssh/id_ed25519" = {
    path = "${homeDirectory}/.ssh/id_ed25519";
    owner = name;
    group = "users";
    mode = "0400";
  };

  nix.settings.trusted-users = [ name ];
  environment.global-persistence.directories = [
    "${homeDirectory}/.ssh"
    "${homeDirectory}/source"
    "${homeDirectory}/.local/share/direnv"
  ];
  systemd.tmpfiles.rules = [
    "d ${homeDirectory}/.ssh 0700 ${name} users -"
    "L+ ${homeDirectory}/.ssh/id_ed25519.pub - - - - ${publicKey}"
  ];
}
