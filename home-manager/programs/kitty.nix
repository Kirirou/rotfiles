{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.custom.kitty;
  inherit (config.custom) terminal;
in
  lib.mkIf cfg.enable {
    programs.kitty = {
      enable = true;
      themeFile = "tokyo_night_storm";
      font = {
        name = terminal.font;
        inherit (terminal) size;
      };
      settings = {
        enable_audio_bell = false;
        copy_on_select = "clipboard";
        scrollback_lines = 10000;
        update_check_interval = 0;
        window_margin_width = terminal.padding;
        single_window_margin_width = terminal.padding;
        tab_bar_edge = "top";
        background_opacity = terminal.opacity;
        confirm_os_window_close = 0;
        # Without this, kitty restores its last OS window size on every new
        # window. If that remembered size happens to equal the monitor's
        # full resolution (e.g. the last kitty window was ever fullscreened),
        # Hyprland auto-promotes the newly mapped window straight into real
        # compositor fullscreen - confirmed live via hyprctl IPC events
        # (fullscreen>>1 fired right as the window mapped, before the shell
        # even set its title) and reproduced/fixed with this exact flag.
        remember_window_size = false;
      };
      keybindings = {
        "ctrl+shift+equal" = "change_font_size all -2.0";
        "ctrl+shift+^" = "change_font_size all +2.0";
        "ctrl+shift+0" = "change_font_size all +2.0";
      };
    };

    home.shellAliases = {
      # change color on ssh
      # ssh = "kitten ssh --kitten=color_scheme=Dracula";
    };
  }
