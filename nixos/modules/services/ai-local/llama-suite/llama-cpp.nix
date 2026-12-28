{
  lib,
  pkgs,
  ...
}:
let
  aiModelsDir = "/mnt/games/AI";
  hf = lib.getExe pkgs.python3Packages.huggingface-hub;
  hfDownload = pkgs.writeShellScriptBin "hf-download" ''
    export HF_HOME=${lib.escapeShellArg aiModelsDir}
    export HF_HUB_CACHE=${lib.escapeShellArg aiModelsDir}
    export LLAMA_CACHE=${lib.escapeShellArg aiModelsDir}
    exec ${hf} download "$@"
  '';
in
{
  environment.systemPackages = [
    pkgs.llama-cpp
    pkgs.python3Packages.huggingface-hub
    hfDownload
  ];

  environment.sessionVariables = {
    HF_HOME = aiModelsDir;
    HF_HUB_CACHE = aiModelsDir;
    LLAMA_CACHE = aiModelsDir;
  };

  environment.variables = {
    HF_HOME = aiModelsDir;
    HF_HUB_CACHE = aiModelsDir;
    LLAMA_CACHE = aiModelsDir;
  };

  systemd.tmpfiles.rules = [
    "d ${aiModelsDir} 0755 tippy users -"
  ];
}
