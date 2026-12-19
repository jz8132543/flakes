{
  pkgs,
  home,
  arx8Home,
  bitwigPackage,
}:
let
  names = [
    "garritan-cfx"
    "garritan-cfx-desktop"
    "vsl-concert-d274"
    "vsl-concert-d274-desktop"
    "vsl-concert-d274-low-latency"
    "com.bitwig.BitwigStudio"
  ];
  files = profile: map (name: profile.xdg.dataFile."applications/${name}.desktop".source) names;
  managedFiles = builtins.attrValues (pkgs.lib.filterAttrs (_: file: file.enable) home.home.file);
in
assert home.home.homeDirectory == "/home/tippy";
assert home.home.profileDirectory == "/mnt/games/Audio/.launcher-state/nix/profile";
assert !home.systemd.user.enable;
assert home.home.activation ? prepareWineAudioDesktop;
assert !(arx8Home.home.activation ? prepareWineAudioDesktop);
assert arx8Home.xdg.dataHome == "/home/tippy/.local/share";
assert builtins.all (name: arx8Home.xdg.dataFile."applications/${name}.desktop".enable) names;
assert builtins.length managedFiles == builtins.length names;
assert builtins.all (
  file: builtins.any (name: pkgs.lib.hasSuffix "applications/${name}.desktop" file.target) names
) managedFiles;
pkgs.runCommand "wine-audio-launchers-test"
  {
    nativeBuildInputs = [ pkgs.python3 ];
  }
  ''
    check_entries() {
      python3 ${./wine-audio-desktop-entries-test.py} \
        ${pkgs.lib.getLib pkgs.glib}/lib/libglib-2.0.so.0 ${bitwigPackage} "$@"
    }
    check_entries ${pkgs.lib.escapeShellArgs (files home)} > /dev/null
    check_entries ${pkgs.lib.escapeShellArgs (files arx8Home)} > "$out"
  ''
