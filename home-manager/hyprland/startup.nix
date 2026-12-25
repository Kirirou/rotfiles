{
  config,
  lib,
  pkgs,
  user,
  ...
}: let
  openOnWorkspace = workspace: program: "[workspace ${toString workspace} silent] ${program}";
in {
  # start hyprland
  custom.shell.profileExtra = lib.mkIf (config.wayland.windowManager.hyprland.enable && config.custom.hyprland.autostart) ''
    if [ "$(tty)" = "/dev/tty1" ]; then
      exec Hyprland &> /dev/null
    fi
  '';

  wayland.windowManager.hyprland.extraConfig = ''
    hl.on("hyprland.start", function()
      hl.exec_cmd("hypr-ipc &")
      hl.exec_cmd("${openOnWorkspace 5 "librewolf"}")
      hl.exec_cmd("${openOnWorkspace 13 "pavucontrol"}")
      hl.exec_cmd("${openOnWorkspace 10 "${config.custom.terminal.exec} --working-directory ~/_CURRENT"}")
      hl.exec_cmd("${openOnWorkspace 10 "nemo ~/_CURRENT"}")
      hl.exec_cmd("${openOnWorkspace 10 "transmission-remote-gtk"}")
      hl.exec_cmd("${openOnWorkspace 10 "liferea"}")
      -- "telegram-desktop" is NOT the real binary name - confirmed when
      -- fixing the same bug in Mango's config (home-manager/mango/
      -- default.nix): home-manager/programs/telegram.nix installs
      -- pkgs.telegram-desktop, which ships a binary literally named
      -- "Telegram" (capital T). The old lowercase name was failing
      -- silently every boot.
      hl.exec_cmd("${openOnWorkspace 8 "Telegram"}")
      -- vesktop/discord was never autostarted here before - added per
      -- explicit request. Uses the actual wrapper script
      -- (home-manager/programs/discord.nix's "discord-vesktop", which sets
      -- -u NIXOS_OZONE_WL and --use-gl=desktop to avoid an Electron/Wayland
      -- rendering issue), not a raw "vesktop" binary call.
      hl.exec_cmd("${openOnWorkspace 3 "nix run nixpkgs#st fish"}")
      hl.exec_cmd("hyprctl eval 'hl.dispatch(hl.dsp.focus({workspace=1}))'")
      hl.exec_cmd("hyprctl eval 'hl.dispatch(hl.dsp.focus({workspace=4}))'")
      -- one long-lived daemon, controlled live via `hyprctl hyprsunset
      -- ...` IPC (see keybinds.nix) instead of being killed/respawned per
      -- keypress - see the comment on the hyprsunset package in
      -- default.nix for why that distinction matters here.
      hl.exec_cmd("${lib.getExe pkgs.hyprsunset} &")
      hl.exec_cmd("${lib.getExe' pkgs.awww "awww-daemon"} &")
      hl.exec_cmd("sleep 1 && ${lib.getExe pkgs.awww} clear &")
      hl.exec_cmd("wallust theme base16-embers &")
      hl.exec_cmd("waybar &")
      hl.exec_cmd("${lib.getExe pkgs.xhost} +local:${user}")
      hl.exec_cmd("hyprctl setcursor ${config.home.pointerCursor.name} ${toString config.home.pointerCursor.size}")
      hl.exec_cmd("${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1 &")
      hl.exec_cmd("fcitx5 &")
      hl.exec_cmd("pactl load-module module-null-sink media.class=Audio/Source/Virtual sink_name=virtualmic channel_map=front-left,front-right &")
      hl.exec_cmd("pactl load-module module-null-sink media.class=Audio/Source/Virtual sink_name=lipsync channel_map=front-left,front-right &")
    end)
  '';
}
