{ inputs, ... }:
{
  imports = [ inputs.uniclipboard.homeManagerModules.default ];

  services.uniclipboard = {
    enable = true;
    autostart = true;
  };
}
