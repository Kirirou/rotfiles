{
  lib,
  pkgs,
  config,
  ...
}: let
  cfg = config.custom.terminal;

  # `zellij terminal` (see home-manager/shell/tmux.nix) is a subcommand, not
  # its own binary, so it can't be used directly wherever custom.terminal.
  # package/exec is expected to behave like a plain terminal-emulator
  # executable (bare call opens an interactive shell; trailing args after
  # "-e" run as the first pane's command, same contract as kitty's "run
  # whatever follows" convention, kept here via the wrapper instead of
  # changing every call site to zellij's own flag spelling). Forwarding "$@"
  # also means this Just Works as the target of xdg-terminal-exec (see
  # nixos/default.nix's `xdg.terminal-exec`): its default calling
  # convention for an unlisted terminal is to prepend "-e" itself, which is
  # already zellij terminal's own flag.
  zellijTerminalBin = pkgs.writeShellApplication {
    name = "zellij-terminal";
    runtimeInputs = [ pkgs.zellij ];
    text = ''exec zellij terminal "$@"'';
  };
  # xdg.terminal-exec looks up a Desktop Entry by "${pname}.desktop" (see
  # nixos/default.nix), which nothing ships for a bare writeShellApplication
  # - without this, Nemo/Thunar's "Open Terminal Here" would silently fail
  # to resolve a default terminal.
  zellijTerminalDesktop = pkgs.makeDesktopItem {
    name = "zellij-terminal";
    desktopName = "Zellij";
    exec = "${zellijTerminalBin}/bin/zellij-terminal";
    terminal = false;
    categories = [ "System" "TerminalEmulator" ];
  };
  zellijTerminal = pkgs.symlinkJoin {
    name = "zellij-terminal";
    paths = [ zellijTerminalBin zellijTerminalDesktop ];
    passthru = { pname = "zellij-terminal"; };
    meta.mainProgram = "zellij-terminal";
  };

  functionModule = lib.types.submodule {
    options = {
      bashBody = lib.mkOption {
        type = lib.types.lines;
        description = "The function body for bash.";
      };
      bashCompletion = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = "The function completion body for bash.";
      };
      fishBody = lib.mkOption {
        type = lib.types.lines;
        description = "The function body for bash.";
      };
      fishCompletion = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = "The completion body for fish.";
      };
    };
  };
in {
  options.custom = {
    terminal = {
      package = lib.mkOption {
        type = lib.types.package;
        # kitty stays installed (programs/kitty.nix, custom.kitty.enable) -
        # this only switches which terminal everything else (SUPER+Return,
        # $TERMINAL, nemo/nautilus "open terminal here", xdg-terminal-exec)
        # launches by default.
        default = zellijTerminal;
        description = "Terminal package to use.";
      };

      exec = lib.mkOption {
        type = lib.types.str;
        default = lib.getExe cfg.package;
        description = "Terminal command to execute other programs.";
      };

      font = lib.mkOption {
        type = lib.types.str;
        default = "Monocraft";
        description = "Font for the terminal.";
      };

      size = lib.mkOption {
        type = lib.types.int;
        default = 11;
        description = "Font size for the terminal.";
      };

      padding = lib.mkOption {
        type = lib.types.int;
        default = 0;
        description = "Padding for the terminal.";
      };

      opacity = lib.mkOption {
        type = lib.types.str;
        default = "0.9";
        description = "Opacity for the terminal.";
      };
    };

    shell = {
      defaultEditor = lib.mkOption {
        type = lib.types.str;
        default = "hx";
        description = "Set which command to use as text editor";
      };
      profileExtra = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = "Extra shell agnostic commands that should be run when initializing a login shell.";
      };

      packages = lib.mkOption {
        type = with lib.types; attrsOf (either str package);
        default = {};
        description = "Attrset of extra shell packages to install and add to pkgs.custom overlay, strings will be converted to writeShellApplication.";
      };

      finalPackages = lib.mkOption {
        type = with lib.types; attrsOf package;
        readOnly = true;
        default =
          lib.mapAttrs (
            name: pkg:
              if lib.isString pkg
              then
                pkgs.writeShellApplication {
                  inherit name;
                  text = pkg;
                }
              else pkg
          )
          config.custom.shell.packages;
        description = "Extra shell packages to install after all entries have been converted to packages.";
      };
    };
  };
}
