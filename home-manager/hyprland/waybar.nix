{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.custom.waybar;
in
lib.mkIf cfg.enable {
  programs.waybar = {
    enable = true;
    # do not use the systemd service as it is flaky and unreliable
    # https://github.com/nix-community/home-manager/issues/3599
  };

  # toggle / launch waybar
  wayland.windowManager.hyprland.extraConfig = ''
    hl.bind("SUPER + v", hl.dsp.exec_cmd("pkill waybar"))
    hl.bind("SUPER + SHIFT + v", hl.dsp.exec_cmd("waybar"))
  '';

  custom = {
    shell.packages = {
      brightness-ddc = pkgs.writeShellApplication {
        name = "brightness-ddc";
        runtimeInputs = with pkgs; [ ddcutil coreutils gnugrep util-linux ];
        text = ''
          #!/usr/bin/env bash

          # DDC/CI over I2C is slow (each getvcp/setvcp can take hundreds of ms
          # to a couple seconds). Waybar fires on-scroll once per scroll tick
          # with no throttling, so scrolling fast used to spawn a new ddcutil
          # process per tick faster than they could complete, piling up dozens
          # of concurrent processes fighting over the same I2C bus and hanging
          # the CPU. Cache the target value locally (skip the slow read on
          # every tick) and debounce the actual write behind a non-blocking
          # lock: only one writer runs at a time, and it applies whatever the
          # latest requested value is once a short burst of scrolling settles.
          state_dir="''${XDG_RUNTIME_DIR:-/tmp}/brightness-ddc"
          mkdir -p "$state_dir"
          target_file="$state_dir/target"
          lock_file="$state_dir/lock"

          get_current_brightness() {
            ddcutil getvcp 10 | grep -oP 'current value = +\K[0-9]+'
          }

          apply_debounced() {
            echo "$1" >"$target_file"
            (
              flock -n 9 || exit 0
              sleep 0.2
              value="$(cat "$target_file")"
              for i in $(seq 1 "$(ddcutil detect --brief | grep -c '^Display')"); do
                ddcutil --sleep-multiplier=0 --display "$i" setvcp 10 "$value"
              done
            ) 9>"$lock_file" &
            disown
          }

          case "$1" in
            get)
              # Waybar polls this every 10s - a real ddcutil getvcp query
              # here means a slow (hundreds of ms to seconds) I2C round
              # trip on a timer forever, which is what was lagging the
              # system. Read the cached target instead; it's already kept
              # current by every set/toggle/up/down below, and only falls
              # back to a real hardware read once, before anything has
              # been cached yet.
              cat "$target_file" 2>/dev/null || get_current_brightness
              ;;
            set)
              apply_debounced "$2"
              ;;
            toggle)
              current=$(get_current_brightness)
              if [ "$current" -gt 50 ]; then
                apply_debounced 0
              else
                apply_debounced 100
              fi
              ;;
            up)
              delta="$2"
              current="$(cat "$target_file" 2>/dev/null || get_current_brightness)"
              new=$((current + delta))
              [ "$new" -gt 100 ] && new=100
              apply_debounced "$new"
              ;;
            down)
              delta="$2"
              current="$(cat "$target_file" 2>/dev/null || get_current_brightness)"
              new=$((current - delta))
              [ "$new" -lt 0 ] && new=0
              apply_debounced "$new"
              ;;
            *)
              echo "Usage: brightness-ddc {get|set <value>|toggle|up <value>|down <value>}"
              exit 1
              ;;
          esac
        '';
      };

      io-load = pkgs.writeShellApplication {
        name = "io-load";
        runtimeInputs = with pkgs; [
          gawk
          coreutils
          util-linux
          zfs
        ];
        text = ''
          #!/usr/bin/env bash

          # /proc/diskstats reads are just an in-kernel counter file (no
          # slow hardware bus like ddcutil's I2C), so a single run is cheap -
          # but still guard with a non-blocking lock so if waybar's interval
          # ever outpaces a slow run, instances can't stack up into the same
          # pile-up-and-lag pattern brightness-ddc had to work around.
          exec {lock_fd}<>"''${XDG_RUNTIME_DIR:-/tmp}/io-load.lock"
          flock -n "$lock_fd" || exit 0

          # Raw kernel names (sdb, nvme0n1) don't say anything about which
          # drive that actually is - resolve each disk to the zpool it's a
          # member of (if any) so the display reads "zroot"/"wdc-blue"
          # instead, since that's what actually matters (eg. zroot is the
          # mismatched SATA+NVMe mirror known to freeze the whole system
          # under sustained saturation - seeing *which* pool is busy is the
          # point).
          declare -A pool_of
          current_pool=""
          while IFS= read -r line; do
            if [[ $line =~ ^[[:space:]]*pool:\ (.*)$ ]]; then
              current_pool="''${BASH_REMATCH[1]}"
            elif [[ $line =~ (/dev/disk/by-id/[^[:space:]]+) ]]; then
              kernel_dev="$(readlink -f "''${BASH_REMATCH[1]}" 2>/dev/null)"
              kernel_name="$(basename "''${kernel_dev:-}")"
              # strip partition suffix (sdb1 -> sdb, nvme0n1p1 -> nvme0n1)
              if [[ $kernel_name =~ ^(nvme[0-9]+n[0-9]+)p[0-9]+$ ]]; then
                kernel_name="''${BASH_REMATCH[1]}"
              elif [[ $kernel_name =~ ^(sd[a-z]+)[0-9]+$ ]]; then
                kernel_name="''${BASH_REMATCH[1]}"
              fi
              [ -n "$kernel_name" ] && pool_of["$kernel_name"]="$current_pool"
            fi
          done < <(zpool status -P 2>/dev/null)

          # /proc/diskstats field 13 ("time spent doing I/Os", ms) is the
          # same counter iostat derives %util from: delta over a fixed
          # wall-clock window, divided by that window in ms. Restrict to
          # whole physical disks (sdX, nvmeXnY) - skip partitions, loop,
          # dm-, zram - so a saturated member of a mirror shows up
          # directly instead of being averaged away.
          declare -A before
          while read -r _ _ name ticks; do
            before["$name"]=$ticks
          done < <(awk '$3 ~ /^sd[a-z]+$/ || $3 ~ /^nvme[0-9]+n[0-9]+$/ {print $1, $2, $3, $13}' /proc/diskstats)

          sleep 1

          # Both pools shown at all times, fixed text every poll - picking a
          # single "busiest" pool/disk to display meant the label and its
          # width changed depending on which one happened to be busier,
          # which jumped the whole bar left of it every time it switched
          # (or went blank at 0%). Always showing both means there's never
          # anything to switch between, so the text is the same length on
          # every single poll.
          declare -A pool_max_pct
          declare -A pool_max_dev
          pool_max_pct[zroot]=-1
          pool_max_pct[wdc-blue]=-1

          while read -r _ _ name ticks; do
            prev=''${before[$name]:-$ticks}
            delta=$((ticks - prev))
            pct=$((delta / 10))
            [ "$pct" -gt 100 ] && pct=100
            pool="''${pool_of[$name]:-}"
            [[ -v pool_max_pct[$pool] ]] || continue
            if [ "$pct" -gt "''${pool_max_pct[$pool]}" ]; then
              pool_max_pct[$pool]=$pct
              pool_max_dev[$pool]=$name
            fi
          done < <(awk '$3 ~ /^sd[a-z]+$/ || $3 ~ /^nvme[0-9]+n[0-9]+$/ {print $1, $2, $3, $13}' /proc/diskstats)

          zroot_pct=''${pool_max_pct[zroot]}
          [ "$zroot_pct" -lt 0 ] && zroot_pct=0
          blue_pct=''${pool_max_pct[wdc-blue]}
          [ "$blue_pct" -lt 0 ] && blue_pct=0

          class="normal"
          max_pct=$(( zroot_pct > blue_pct ? zroot_pct : blue_pct ))
          [ "$max_pct" -ge 70 ] && class="warning"
          [ "$max_pct" -ge 90 ] && class="critical"

          # zero-pad, not space-pad: still fixed width, but doesn't leave a
          # visible gap between the label and the number on low percentages
          printf -v zroot_padded '%03d' "$zroot_pct"
          printf -v blue_padded '%03d' "$blue_pct"

          printf '{"text":"zroot:%s%%  wdc-blue:%s%%","class":"%s","tooltip":"zroot: %s at %s%% util  |  wdc-blue: %s at %s%% util"}\n' \
            "$zroot_padded" "$blue_padded" "$class" \
            "''${pool_max_dev[zroot]:-none}" "$zroot_pct" "''${pool_max_dev[wdc-blue]:-none}" "$blue_pct"
        '';
      };
    };

    waybar.config =
      let
        alertSpan = s: ''<span color="{{color4}}">${s}</span>'';
        displays = config.custom.displays;
        focusWorkspace = pkgs.writeShellScriptBin "hypr-focus-workspace" ''
          exec hyprctl eval "hl.dispatch(hl.dsp.focus({workspace=$1}))"
        '';
      in
      {
        backlight = {
          format = "{icon}   {percent}%";
          format-icons = [
            "󰃞"
            "󰃟"
            "󰃝"
            "󰃠"
          ];
          # on-scroll-down = "${lib.getExe pkgs.brightnessctl} s 1%-";
          # on-scroll-up = "${lib.getExe pkgs.brightnessctl} s +1%";
        };

        output = [ (lib.head displays).display_name_output ];

        battery = lib.mkIf config.custom.battery.enable {
          format = "{icon}    {capacity}%";
          format-charging = "     {capacity}%";
          format-icons = [
            ""
            ""
            ""
            ""
            ""
          ];
          states = {
            critical = 20;
          };
          tooltip = false;
        };

        clock = {
          calendar = {
            actions = {
              on-click-right = "mode";
              on-scroll-down = "shift_down";
              on-scroll-up = "shift_up";
            };
            format = {
              days = "<span color='{{color4}}'><b>{}</b></span>";
              months = "<span color='{{foreground}}'><b>{}</b></span>";
              today = "<span color='{{color3}}'><b><u>{}</u></b></span>";
              weekdays = "<span color='{{color5}}'><b>{}</b></span>";
            };
            mode = "year";
            mode-mon-col = 3;
            on-scroll = 1;
          };
          format-alt = "󰥔 {:%H:%M:%S-%Z %Y-%m-%d}";
          format = "󰥔 {:%H:%M:%S 󰸗 %a, %d %b %Y} ";
          # format = "󰥔   {:%H:%M}";
          # format-alt = "  {:%a, %d %b %Y}";
          interval = 1;
          tooltip-format = "<tt><small>{calendar}</small></tt>";
        };

        memory = {
          interval = 3;
          format = "{used:0.1f}G|{total:0.1f}G ";
        };
        cpu = {
          interval = 3;
          format = "{usage}%|1m:{load1}|5m:{load5}|15m:{load15} ";
        };

        temperature = {
          hwmon-path = cfg.hwmon;
          interval = 3;
          format = "{temperatureC}°C ";
        };

        "custom/nix" = {
          format = "󱄅";
          on-click = "hypr-wallpaper";
          on-click-right = "wallpapers-select";
          tooltip = false;
        };

        "custom/shade" = {
          format = "";
          on-click = "hyprshade toggle blue-light-filter";
          # on-click-right = "hyprshade on vibrance";
          on-click-right = "hyprshade toggle blue-light-filter2";
          on-click-middle = "hyprshade off";
          tooltip = false;
        };
        "custom/brightness-ddc" = {
          format = "󰃠 {}%";
          interval = 10;
          exec = "${lib.getExe config.custom.shell.packages.brightness-ddc} get";
          on-click-right = "${lib.getExe config.custom.shell.packages.brightness-ddc} set 100";
          on-click = "${lib.getExe config.custom.shell.packages.brightness-ddc} set 0";
          on-click-middle = "${lib.getExe config.custom.shell.packages.brightness-ddc} toggle";
          on-scroll-down = "${lib.getExe config.custom.shell.packages.brightness-ddc} down 20";
          on-scroll-up = "${lib.getExe config.custom.shell.packages.brightness-ddc} up 20";
          tooltip = false;
        };

        "custom/io" = {
          format = "󰋊 {}";
          interval = 1;
          return-type = "json";
          exec = "${lib.getExe config.custom.shell.packages.io-load}";
        };


        idle_inhibitor = lib.mkIf cfg.idle-inhibitor {
          format = "{icon}";
          format-icons = {
            activated = alertSpan "";
            deactivated = "";
          };
        };

        "hyprland/workspaces" = {
          on-click = "${lib.getExe focusWorkspace} {id}";
        };

        "hyprland/window" = {
          rewrite = {
            # strip the application name
            "(.*) - (.*)" = "$1";
          };
          separate-outputs = true;
        };

        layer = "top";
        margin-right = "600";

        modules-center = [ "hyprland/workspaces"  ];

        modules-left = [
          "clock" 
          "memory"
          "temperature"
          "cpu"
          "network"
          "backlight"
          "custom/shade"
          "custom/brightness-ddc"
          "custom/nix"
          "tray"
        ] ++ (lib.optional cfg.idle-inhibitor "idle_inhibitor") ++ [  ];

        tray = { };

        modules-right =
          [
            "hyprland/window"
            "custom/io"
          ]
          ++ (lib.optional config.custom.battery.enable "battery")
          ++ [ "clock" ];

        network =
          {
            format-disconnected = alertSpan "󰖪    Offline";
            tooltip = false;
          }
          // (
            if config.custom.wifi.enable then
              {
                format = "    {essid}";
                on-click = "${config.xdg.configHome}/rofi/rofi-wifi-menu";
                # the zellij-terminal wrapper forwards args straight to
                # `zellij terminal`, which treats a bare trailing word as a
                # session name to attach to, not a command - needs -e to
                # actually run nmtui (same flag xdg-terminal-exec itself
                # defaults to for an unlisted terminal, see terminal.nix)
                on-click-right = "${config.custom.terminal.exec} -e nmtui";
              }
            else
              { format-ethernet = ""; }
          );

        position = "top";

        start_hidden = cfg.hidden;
      };

    wallust = {
      nixJson.persistent_workspaces = cfg.persistent-workspaces;

      templates = {
        "waybar.jsonc" = {
          text = lib.strings.toJSON cfg.config;
          target = "${config.xdg.configHome}/waybar/config.jsonc";
        };
        "waybar.css" =
          let
            margin = "5px";
            baseModuleCss = ''
              font-family: ${config.custom.fonts.monospace};
              font-weight: bold;
              color: {{foreground}};
              transition: none;
              color: #fecdb2;
              text-shadow: 1px 1px 2px rgba(0,0,0,0.8);
              border-bottom:  1px solid transparent;
              padding-left: ${margin};
              padding-right: ${margin};
            '';
            mkModuleClassName =
              mod:
              "#${
                lib.replaceStrings
                  [
                    "hyprland/"
                    "/"
                  ]
                  [
                    ""
                    "-"
                  ]
                  mod
              }";
            mkModulesCss =
              arr:
              lib.concatMapStringsSep "\n" (mod: ''
                ${mkModuleClassName mod} {
                  ${baseModuleCss}
                }'') arr;
          in
          let
            cssText =
              ''
                * {
                  border: none;
                  border-radius: 0;
                }

                #waybar {
                  background: rgba(0,0,0,0.0);
                  font-size: 14px;
                  color: #fecdb2;
                }

                ${mkModulesCss cfg.config.modules-left}
                ${mkModulesCss cfg.config.modules-center}
                ${mkModulesCss cfg.config.modules-right}


                ${mkModuleClassName "custom/nix"} {
                  font-size: 20px;
                }

                ${mkModuleClassName "custom/io"} {
                  /* Both pool names/percentages are always shown (fixed
                     text, nothing to switch between) - min-width is just a
                     belt-and-suspenders guard against layout shift. The
                     background/border set it apart as its own block - as
                     plain text it blended into the window title and clock
                     on either side. */
                  min-width: 230px;
                  background: rgba(255, 255, 255, 0.08);
                  border: 1px solid rgba(255, 255, 255, 0.15);
                  border-radius: 4px;
                  padding-left: 10px;
                  padding-right: 10px;
                  margin-left: 4px;
                  margin-right: 4px;
                }
                ${mkModuleClassName "custom/io"}.warning {
                  color: {{color3}};
                }
                ${mkModuleClassName "custom/io"}.critical {
                  color: {{color4}};
                }

                ${mkModuleClassName "hyprland/workspaces"} * {
                  font-size: 14px;
                }

                #workspaces button {
                  ${baseModuleCss}
                  padding-left: 4px;
                  padding-right: 4px;
                }

                #workspaces button.active {
                  border-top:  1px solid black;
                  color: black;
                  background-color: rgba(255,255,255, 0.85);
                  transition: 200ms;
                  transition-duration: 200ms;
                }
              ''
              + lib.optionalString cfg.idle-inhibitor ''
                ${mkModuleClassName "idle_inhibitor"} {
                  font-size: 16px;
                }
              ''
              +
                # remove padding for the outermost modules
                ''
                  ${mkModuleClassName (lib.head cfg.config.modules-left)} {
                    padding-left: 0;
                    margin-left: ${margin};
                  }
                  ${mkModuleClassName (lib.last cfg.config.modules-right)} {
                    padding-right: 0;
                    margin-right: ${margin};
                  }
                '';
            # GTK's CSS is only a subset of real CSS - these look valid but
            # silently don't exist there. Caught this the hard way once
            # (text-align broke the whole stylesheet, and waybar with it,
            # at runtime instead of just doing nothing) - check for the
            # common web-CSS-habit mistakes at build time every time
            # instead.
            unsupportedCssProps = [
              "text-align"
              "float"
              "display"
              "position"
              "overflow"
              "z-index"
              "white-space"
              "vertical-align"
              "cursor"
              "flex"
              "flex-direction"
              "justify-content"
              "align-items"
              "grid-template-columns"
              "line-height"
            ];
            usedBadProps = lib.filter (p: lib.hasInfix "${p}:" cssText) unsupportedCssProps;
          in
          if usedBadProps != [ ] then
            throw ''
              waybar.css uses CSS propert${if builtins.length usedBadProps == 1 then "y" else "ies"} GTK's CSS doesn't support: ${lib.concatStringsSep ", " usedBadProps}
              GTK only implements a subset of real CSS - see https://docs.gtk.org/gtk4/css-properties.html
            ''
          else
            {
              text = cssText;
              target = "${config.xdg.configHome}/waybar/style.css";
            };
      };
    };
  };
}
