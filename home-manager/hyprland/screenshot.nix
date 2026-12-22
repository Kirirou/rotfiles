{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  focal = inputs.focal.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
    ocr = true;
  };
  iso8601 = "%Y-%m-%dT%H:%M:%S%z";
  # screenshot with rofi options to preselect
in {
  config = lib.mkIf config.wayland.windowManager.hyprland.enable {
    home.packages =
      with pkgs; [
        swappy
        wf-recorder
        focal
      ];


    # swappy conf
    xdg.configFile."swappy/config".text = lib.generators.toINI { } {
      default = {
        save_dir = "${config.xdg.userDirs.pictures}/Screenshots";
        save_filename_format = "${iso8601}";
        show_panel = false;
        line_size = 5;
        text_size = 20;
        paint_mode = "brush";
        early_exit = false;
        fill_shape = false;
      };
    };

    custom.waybar = {
      config = {
        "custom/focal" = {
          exec = # sh
            ''focal-waybar --recording "󰑋"'';
          format = "{}";
          # hide-empty-text = true;
          # return-type = "json";
          on-click = "focal video --stop";
          interval = 2; # poll every 2s
        };

        modules-left = lib.mkBefore [ "custom/focal" ];
      };
    };

    wayland.windowManager.hyprland.extraConfig = ''
      -- flake.nix's focal input is rev-pinned to 3912ff7 (pre-"noctalia"
      -- refactor): the newer rev (9ece18c) silently stopped copying
      -- captures to the clipboard at all (confirmed directly - same
      -- command, old binary puts image/png on the clipboard, new one puts
      -- nothing, tried --no-noctalia too, didn't help). Old binary needs
      -- the old flag names (--no-rounded-windows, --rofi), not --menu rofi.
      hl.bind("SUPER + SHIFT + backslash", hl.dsp.exec_cmd("focal image --area selection --no-notify --no-save --no-rounded-windows"))
      hl.bind("SUPER + backslash", hl.dsp.exec_cmd("focal image --edit swappy --rofi --no-rounded-windows"))
      hl.bind("SUPER + CTRL + backslash", hl.dsp.exec_cmd("focal image --area selection --ocr"))
      hl.bind("ALT + backslash", hl.dsp.exec_cmd("focal video --rofi --no-rounded-windows"))
    '';
  };
}
