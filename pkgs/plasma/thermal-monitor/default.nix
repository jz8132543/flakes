{
  lib,
  callPackage,
  fetchurl,
  kdePackages,
}:
let
  version = "0.2.8";
  rev = "aa4834b29e297330cb3bd95ee77abda387e2f668";
in
callPackage ../mk-plasmoid.nix { } {
  pname = "plasma-thermal-monitor";
  inherit version;
  plasmoidId = "org.kde.olib.thermalmonitor";
  src = fetchurl {
    name = "thermalmonitor-${version}.tar.gz";
    url = "https://invent.kde.org/olib/thermalmonitor/-/archive/${rev}/thermalmonitor-${rev}.tar.gz";
    hash = "sha256-dpU0TLV83HD/3Y5ipKw1dRSq+fqBdUEw7X0MGJOqKOQ=";
  };
  propagatedUserEnvPkgs = with kdePackages; [
    kcmutils
    kdeclarative
    kitemmodels
    kquickcharts
    ksvg
    ksystemstats
    libksysguard
  ];
  meta = {
    description = "Plasma 6 temperature monitor using KDE system sensors";
    homepage = "https://invent.kde.org/olib/thermalmonitor";
    license = lib.licenses.mit;
  };
}
