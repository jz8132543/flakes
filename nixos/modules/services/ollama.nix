{ config, ... }:
{
  services = {
    ollama = {
      enable = true;
      loadModels = [
        "deepseek-r1:7B"
        "deepseek-r1:14B"
      ];
      port = config.ports.ollama-api;
    };
  };
}
