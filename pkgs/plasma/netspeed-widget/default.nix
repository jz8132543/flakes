{
  lib,
  callPackage,
  fetchurl,
  gawk,
  kdePackages,
}:
let
  version = "3.1";
  rev = "5f54d7515c8770a7e81f1edd6bab429ff0f5db21";
in
callPackage ../mk-plasmoid.nix { } {
  pname = "plasma-netspeed-widget";
  inherit version;
  plasmoidId = "org.kde.netspeedWidget";
  src = fetchurl {
    name = "netspeed-widget-${version}.tar.gz";
    url = "https://codeload.github.com/dfaust/plasma-applet-netspeed-widget/tar.gz/${rev}";
    hash = "sha256-i3mxxgQoFEWxPLcAOH/052kYaR/eFDyO+W8qiqI1N1Q=";
  };
  propagatedUserEnvPkgs = [
    gawk
    kdePackages.kdeplasma-addons
    kdePackages.plasma5support
  ];
  meta = {
    description = "Plasma 6 widget displaying upload and download rates";
    homepage = "https://github.com/dfaust/plasma-applet-netspeed-widget";
    license = lib.licenses.gpl2Plus;
  };
}
