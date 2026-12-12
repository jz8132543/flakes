{
  lib,
  callPackage,
  fetchurl,
  kdePackages,
}:
let
  version = "3.5.0";
in
callPackage ../mk-plasmoid.nix { } {
  pname = "plasma-resources-monitor";
  inherit version;
  plasmoidId = "org.kde.plasma.resources-monitor";
  releasePlasmoid = true;
  src = fetchurl {
    url = "https://github.com/orblazer/plasma-applet-resources-monitor/releases/download/v${version}/resources-monitor-${version}.plasmoid";
    hash = "sha256-LqZx9U45u26n2fejam+c/1M/iTEFInNAqFfkb4xjHW4=";
  };
  propagatedUserEnvPkgs = with kdePackages; [
    kcmutils
    kitemmodels
    kquickcharts
    ksystemstats
    libksysguard
    plasma-desktop
    plasma5support
  ];
  meta = {
    description = "Configurable graphs and text readouts for system resources on Plasma 6";
    homepage = "https://github.com/orblazer/plasma-applet-resources-monitor";
    license = lib.licenses.gpl3Plus;
  };
}
