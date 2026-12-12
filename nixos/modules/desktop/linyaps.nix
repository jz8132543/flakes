{ pkgs, ... }:
{
  services.linyaps.enable = true;
  environment.systemPackages = [ pkgs.linglong-store ];
  xdg.icons.enable = true;
  xdg.sounds.enable = true;
}
