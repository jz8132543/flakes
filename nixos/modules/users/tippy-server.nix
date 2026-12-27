{
  lib,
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
    sopsFile = config.sops-file.namespace "ssh";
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
    "d ${homeDirectory} 0755 ${name} users -"
    "z ${homeDirectory} 0755 ${name} users -"
    "d ${homeDirectory}/.local 0755 ${name} users -"
    "z ${homeDirectory}/.local 0755 ${name} users -"
    "d ${homeDirectory}/.ssh 0700 ${name} users -"
    "L+ ${homeDirectory}/.ssh/id_ed25519.pub - - - - ${publicKey}"
  ];
  system.activationScripts.tippy-home-directory = {
    deps = [
      "users"
      "groups"
    ];
    text = ''
      ${pkgs.coreutils}/bin/install -d -m 0755 -o ${name} -g users \
        ${lib.escapeShellArg homeDirectory} ${lib.escapeShellArg "${homeDirectory}/.local"}
    '';
  };
}
