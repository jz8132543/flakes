{
  config,
  lib,
  ...
}:
{
  options.services.local-llm.settings = {
    modelRoot = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/games/AI";
      description = "Mutable storage root for local model files and caches.";
    };

    strata = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Automatically prepare the configured Strata model on the model disk.";
      };

      dataDir = lib.mkOption {
        type = lib.types.str;
        default = "${config.services.local-llm.settings.modelRoot}/strata";
        description = "Directory where Strata stores IQ3_XXS files and generated state.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = config.ports.strata;
        description = "Loopback API port used by the Strata managed runtime.";
      };

      family = lib.mkOption {
        type = lib.types.str;
        default = "qwen4-35b-a3b";
        description = "Strata model family passed to the preparation command.";
      };

      model = lib.mkOption {
        type = lib.types.str;
        default = "Ultra";
        description = "Strata model identifier.";
      };

      context = lib.mkOption {
        type = lib.types.str;
        default = "8192";
        description = "Initial Strata context size.";
      };

      parallel = lib.mkOption {
        type = lib.types.ints.positive;
        default = 1;
        description = "Initial Strata request parallelism.";
      };

      lowRam = lib.mkOption {
        type = lib.types.enum [
          "auto"
          "on"
          "off"
          "resident"
          "mmap"
        ];
        default = "auto";
        description = "Strata low-memory expert loading policy.";
      };

      vision = lib.mkOption {
        type = lib.types.enum [
          "yes"
          "no"
          "none"
          "cpu"
          "gpu"
        ];
        default = "no";
        description = "Strata vision reader mode.";
      };

      source = lib.mkOption {
        type = lib.types.enum [
          "auto"
          "huggingface"
          "modelscope"
        ];
        default = "auto";
        description = "Upstream source used by Strata for model downloads.";
      };

      downloadProxy = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional HTTP proxy used only by Strata's model preparation service.";
      };

    };

    strataUltra = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable the separate Qwen4-35B-A3B Ultra runtime.";
      };
      dataDir = lib.mkOption {
        type = lib.types.str;
        default = "${config.services.local-llm.settings.modelRoot}/strata-ultra";
        description = "Mutable model, component and runtime data for Qwen4 Ultra.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = config.ports."strata-ultra";
        description = "Loopback API port for the Qwen4 Ultra runtime.";
      };
      context = lib.mkOption {
        type = lib.types.ints.positive;
        default = 8192;
        description = "Qwen4 Ultra context length.";
      };
      proxy = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "HTTP proxy used only while preparing the Qwen4 Ultra model.";
      };
    };

    duet = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Automatically download the configured DuET model into the model disk cache.";
      };

      modelDir = lib.mkOption {
        type = lib.types.str;
        default = "${config.services.local-llm.settings.modelRoot}/duet";
        description = "Mutable Hugging Face cache for DuET weights.";
      };

      model = lib.mkOption {
        type = lib.types.str;
        default = "Wayne42/DuET";
        description = "Hugging Face model repository used by DuET.";
      };
    };
  };
}
