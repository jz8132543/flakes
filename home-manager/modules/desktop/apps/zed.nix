{ pkgs, ... }:
{
  programs.zed-editor = {
    enable = true;
    defaultEditor = true;
    installRemoteServer = true;

    # Make Zed useful immediately for NixOS work as well as common application
    # projects. All tools are exposed through Zed's wrapped launcher PATH.
    extraPackages = with pkgs; [
      nixfmt
      statix
      deadnix
      nil
      nixd
      lua-language-server
      terraform-ls
      tflint
      vscode-langservers-extracted
      typescript
      typescript-language-server
      bash-language-server
      dockerfile-language-server
      efm-langserver
      shellcheck
      shfmt
      taplo
      yaml-language-server
      eslint_d
      prettierd
      prettier
      stylua
      gopls
      pyright
      ruff
      rust-analyzer
      clang-tools
      marksman
      sqls
      go
      gcc
      nodejs
      python3
      uv
      ripgrep
      fd
      jq
      git
      nix-output-monitor
      nix-tree
      nurl
      manix
    ];

    extensions = [
      "nix"
      "toml"
      "yaml"
      "json"
      "html"
      "css"
      "javascript"
      "typescript"
      "python"
      "rust"
      "golang"
      "lua"
      "terraform"
      "dockerfile"
      "docker-compose"
      "shell-script"
      "markdown"
      "xml"
      "sql"
      "graphql"
      "csv"
      "make"
      "git-firefly"
      "material-icon-theme"
    ];

    userSettings = {
      theme = {
        mode = "system";
        light = "One Light";
        dark = "One Dark";
      };
      icon_theme = "Material Icon Theme";
      ui_font_size = 14;
      buffer_font_size = 14;
      ui_font_family = "Inter";
      buffer_font_family = "JetBrains Mono";
      buffer_font_weight = 400;
      base_keymap = "VSCode";
      vim_mode = false;
      relative_line_numbers = "enabled";
      gutter = {
        line_numbers = true;
        runnables = true;
        bookmarks = true;
        breakpoints = true;
        folds = true;
      };
      show_whitespaces = "selection";
      soft_wrap = "editor_width";
      preferred_line_length = 100;
      tab_size = 2;
      hard_tabs = false;
      scrolloff = 8;
      cursor_blink = true;
      use_autoclose = true;
      use_auto_surround = true;
      show_completions_on_input = true;
      show_completion_documentation = true;
      show_edit_predictions = true;
      inlay_hints = {
        enabled = true;
      };
      hover_popover_enabled = true;
      auto_signature_help = true;
      ensure_final_newline_on_save = true;
      format_on_save = "on";
      autosave = {
        after_delay = {
          milliseconds = 1000;
        };
      };

      project_panel = {
        button = true;
        dock = "left";
        default_width = 320;
        starts_open = true;
        show_diagnostics = "all";
        git_status = true;
      };
      outline_panel = {
        button = true;
        dock = "right";
        default_width = 320;
      };
      git_panel = {
        button = true;
      };
      collaboration_panel = {
        button = true;
      };
      terminal = {
        button = true;
        dock = "bottom";
        default_width = 640;
        default_height = 320;
      };
      tabs = {
        file_icons = true;
        git_status = true;
        show_diagnostics = "all";
        close_position = "right";
        activate_on_close = "history";
      };
      toolbar = {
        breadcrumbs = true;
        quick_actions = true;
        selections_menu = true;
        agent_review = true;
      };
      minimap = {
        show = "always";
        display_in = "all_editors";
        max_width_columns = 80;
        thumb = "hover";
        thumb_border = "left_open";
        current_line_highlight = "line";
      };
      scrollbar = {
        show = "auto";
        cursors = true;
        git_diff = true;
        search_results = true;
      };
      git = {
        inline_blame = {
          enabled = true;
          show_commit_summary = true;
          location = "inline";
        };
      };
      search = {
        case_sensitive = false;
        whole_word = false;
        regex = true;
        include_ignored = false;
      };
      file_scan_exclusions = [
        "**/.git"
        "**/.direnv"
        "**/node_modules"
        "**/target"
        "**/result"
        "**/.venv"
        "**/__pycache__"
      ];

      # Keep language servers deterministic and make the project's preferred
      # formatters available without relying on an interactive shell profile.
      languages = {
        Nix = {
          language_servers = [
            "nixd"
            "nil"
          ];
          formatter = {
            external = {
              command = "nixfmt";
              arguments = [ ];
            };
          };
        };
        Rust = {
          language_servers = [ "rust-analyzer" ];
          formatter = {
            language_server = {
              name = "rust-analyzer";
            };
          };
        };
        Go = {
          language_servers = [ "gopls" ];
          formatter = {
            language_server = {
              name = "gopls";
            };
          };
        };
        Python = {
          language_servers = [
            "pyright"
            "ruff"
          ];
          formatter = {
            external = {
              command = "ruff";
              arguments = [
                "format"
                "--stdin-filename"
                "{buffer_path}"
                "-"
              ];
            };
          };
        };
        JavaScript = {
          language_servers = [ "typescript-language-server" ];
          formatter = {
            external = {
              command = "prettier";
              arguments = [
                "--stdin-filepath"
                "{buffer_path}"
              ];
            };
          };
        };
        TypeScript = {
          language_servers = [ "typescript-language-server" ];
          formatter = {
            external = {
              command = "prettier";
              arguments = [
                "--stdin-filepath"
                "{buffer_path}"
              ];
            };
          };
        };
        JSON = {
          formatter = {
            external = {
              command = "prettier";
              arguments = [
                "--stdin-filepath"
                "{buffer_path}"
              ];
            };
          };
        };
        YAML = {
          formatter = {
            external = {
              command = "prettier";
              arguments = [
                "--stdin-filepath"
                "{buffer_path}"
              ];
            };
          };
        };
        TOML = {
          language_servers = [ "taplo" ];
          formatter = {
            language_server = {
              name = "taplo";
            };
          };
        };
        Lua = {
          language_servers = [ "lua-language-server" ];
          formatter = {
            external = {
              command = "stylua";
              arguments = [ "-" ];
            };
          };
        };
        "Shell Script" = {
          language_servers = [ "bash-language-server" ];
          formatter = {
            external = {
              command = "shfmt";
              arguments = [
                "-i"
                "2"
              ];
            };
          };
        };
        Markdown = {
          language_servers = [ "marksman" ];
          formatter = {
            external = {
              command = "prettier";
              arguments = [
                "--stdin-filepath"
                "{buffer_path}"
              ];
            };
          };
        };
        Terraform = {
          language_servers = [ "terraform-ls" ];
          formatter = {
            language_server = {
              name = "terraform-ls";
            };
          };
        };
        C = {
          language_servers = [ "clangd" ];
          formatter = {
            external = {
              command = "clang-format";
              arguments = [ "--assume-filename={buffer_path}" ];
            };
          };
        };
        "C++" = {
          language_servers = [ "clangd" ];
          formatter = {
            external = {
              command = "clang-format";
              arguments = [ "--assume-filename={buffer_path}" ];
            };
          };
        };
      };

      # Enable Zed's integrated agent interface; credentials and model choice
      # remain in Zed's user-owned secure settings rather than this repository.
      agent = {
        enabled = true;
        button = true;
        dock = "right";
        default_width = 420;
        flexible = false;
        max_idle_retained_threads = 8;
        default_model.enable_thinking = true;
        auto_compact = {
          enabled = true;
          threshold = "90%";
        };
        expand_edit_card = true;
        expand_terminal_card = true;
        show_turn_stats = true;
        play_sound_when_agent_done = "when_hidden";
        tool_permissions.default = "confirm";
        threads_sidebar = {
          position = "right";
          default_width = 360;
          auto_open = true;
        };
      };
      disable_ai = false;
      edit_predictions = {
        provider = "zed";
        button = true;
      };
      debugger = {
        button = true;
        dock = "bottom";
        save_breakpoints = true;
      };
      telemetry = {
        diagnostics = false;
        metrics = false;
      };
    };

    userKeymaps = [
      {
        context = "Workspace";
        bindings = {
          "ctrl-shift-p" = "command_palette::Toggle";
          "ctrl-p" = "file_finder::Toggle";
          "ctrl-shift-f" = "workspace::Search";
          "ctrl-`" = "terminal_panel::ToggleFocus";
          "ctrl-shift-e" = "project_panel::ToggleFocus";
          "ctrl-shift-g" = "git_panel::ToggleFocus";
          "ctrl-shift-o" = "outline::Toggle";
          "ctrl-w" = "pane::CloseActiveItem";
          "ctrl-tab" = "pane::ActivateNextItem";
          "ctrl-shift-tab" = "pane::ActivatePreviousItem";
        };
      }
      {
        context = "Editor";
        bindings = {
          "ctrl-alt-l" = "editor::Format";
          "ctrl-\\" = "editor::ToggleFold";
          "ctrl-shift-\\" = "editor::UnfoldAll";
          "ctrl-shift-k" = "editor::DeleteLine";
          "alt-up" = "editor::MoveLineUp";
          "alt-down" = "editor::MoveLineDown";
          "f12" = "editor::GoToDefinition";
          "shift-f12" = "editor::FindAllReferences";
          "f2" = "editor::Rename";
        };
      }
    ];

    userTasks = [
      {
        label = "Format current file with nixfmt";
        command = "nixfmt";
        args = [ "$ZED_FILE" ];
        use_new_terminal = false;
        allow_concurrent_runs = true;
      }
      {
        label = "Run flake evaluation checks";
        command = "nix";
        args = [
          "flake"
          "check"
          "--no-build"
          "--no-update-lock-file"
        ];
        cwd = "$ZED_WORKTREE_ROOT";
        use_new_terminal = true;
      }
      {
        label = "Show Git status";
        command = "git";
        args = [
          "status"
          "--short"
        ];
        cwd = "$ZED_WORKTREE_ROOT";
        use_new_terminal = false;
      }
    ];
  };

  home.global-persistence.directories = [
    ".config/zed"
    ".cache/zed"
    ".local/share/zed"
  ];
}
