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

      io-culprit = pkgs.writeShellApplication {
        name = "io-culprit";
        runtimeInputs = with pkgs; [
          gawk
          coreutils
        ];
        text = ''
          #!/usr/bin/env bash

          # Same /proc/[pid]/io delta technique as before, but now keyed by
          # process *name* (not raw pid - short-lived pids, eg. browser tab
          # processes, would otherwise each start a fresh "busiest" contest
          # from zero and never reveal who's sustained) and fed into a
          # decaying running sum that persists across polls in a state file,
          # instead of judging each 1s snapshot in isolation. Every poll:
          # decay the existing sum by 1/60 then add this poll's delta. That
          # makes a process that's been steadily writing for a while clearly
          # outrank brief blips (their contribution decays away in roughly
          # a minute), while a genuine one-off spike still shows up
          # immediately since it's added in full the instant it happens -
          # one number answers both "who's sustained" and "who's spiking".
          state_dir="''${XDG_RUNTIME_DIR:-/tmp}"
          state_file="$state_dir/io-culprit.state"
          exec {lock_fd}<>"$state_dir/io-culprit.lock"
          flock -n "$lock_fd" || exit 0

          decay_n=60

          declare -A prev_abs_r prev_abs_w cum_r cum_w
          prev_ts=0
          if [ -f "$state_file" ]; then
            # process names can contain spaces (eg. browser content
            # processes show up as "Isolated Web Co") - `read` can't know
            # where such a name ends unless it's the *last* field, so the
            # on-disk record order is "C <r> <w> <name>", not "name first"
            # like the P (pid-keyed, never has spaces) records below.
            # guard every numeric field with a digit check before use - a
            # state file from a previous build with a different field
            # order (this has already happened once across a deploy) would
            # otherwise silently load a process name into a byte-count slot,
            # which then blows up as "<name>: unbound variable" the next
            # time it hits arithmetic. Skip anything that doesn't look like
            # a plain non-negative integer instead of trusting the on-disk
            # format - worst case is just losing one stale line, not a
            # crashing module.
            is_int='^[0-9]+$'
            while read -r kind a b c; do
              case "$kind" in
                T) [[ $a =~ $is_int ]] && prev_ts=$a ;;
                P) [[ $b =~ $is_int && $c =~ $is_int ]] && { prev_abs_r[$a]=$b; prev_abs_w[$a]=$c; } ;;
                C) [[ $a =~ $is_int && $b =~ $is_int ]] && { cum_r[$c]=$a; cum_w[$c]=$b; } ;;
              esac
            done <"$state_file"
          fi

          now=$(date +%s)
          elapsed=$(( now - prev_ts ))
          [ "$elapsed" -le 0 ] && elapsed=1

          declare -A cur_abs_r cur_abs_w tick_delta_r tick_delta_w
          for f in /proc/[0-9]*/io; do
            pid="''${f#/proc/}"
            pid="''${pid%/io}"
            read -r rbytes wbytes < <(awk '/^read_bytes:/{r=$2} /^write_bytes:/{w=$2} END{print r+0, w+0}' "$f" 2>/dev/null) || continue
            [ -z "''${rbytes:-}" ] && continue
            name="$(tr -d '\0' < "/proc/$pid/comm" 2>/dev/null)" || continue
            cur_abs_r[$pid]=$rbytes
            cur_abs_w[$pid]=$wbytes

            prev_r="''${prev_abs_r[$pid]:-$rbytes}"
            prev_w="''${prev_abs_w[$pid]:-$wbytes}"
            delta_r=$(( rbytes - prev_r ))
            delta_w=$(( wbytes - prev_w ))
            [ "$delta_r" -lt 0 ] && delta_r=0
            [ "$delta_w" -lt 0 ] && delta_w=0
            tick_delta_r[$name]=$(( ''${tick_delta_r[$name]:-0} + delta_r ))
            tick_delta_w[$name]=$(( ''${tick_delta_w[$name]:-0} + delta_w ))
          done

          # decay every name we've ever seen, including ones not present
          # this tick (so a process that just exited fades out over the
          # next minute instead of vanishing or freezing in place)
          for name in "''${!cum_r[@]}" "''${!cum_w[@]}"; do
            cum_r[$name]=$(( ''${cum_r[$name]:-0} - ''${cum_r[$name]:-0} / decay_n ))
            cum_w[$name]=$(( ''${cum_w[$name]:-0} - ''${cum_w[$name]:-0} / decay_n ))
          done
          for name in "''${!tick_delta_r[@]}" "''${!tick_delta_w[@]}"; do
            cum_r[$name]=$(( ''${cum_r[$name]:-0} + ''${tick_delta_r[$name]:-0} ))
            cum_w[$name]=$(( ''${cum_w[$name]:-0} + ''${tick_delta_w[$name]:-0} ))
          done

          # prune noise floor so the state file doesn't grow forever
          for name in "''${!cum_r[@]}"; do
            if [ "''${cum_r[$name]}" -lt 1024 ] && [ "''${cum_w[$name]:-0}" -lt 1024 ]; then
              unset -v "cum_r[$name]" "cum_w[$name]"
            fi
          done

          {
            printf 'T %s\n' "$now"
            for pid in "''${!cur_abs_r[@]}"; do
              printf 'P %s %s %s\n' "$pid" "''${cur_abs_r[$pid]}" "''${cur_abs_w[$pid]}"
            done
            for name in "''${!cum_r[@]}"; do
              printf 'C %s %s %s\n' "''${cum_r[$name]}" "''${cum_w[$name]:-0}" "$name"
            done
          } >"$state_file"

          leader=""
          leader_cum=-1
          for name in "''${!cum_r[@]}"; do
            total=$(( ''${cum_r[$name]} + ''${cum_w[$name]:-0} ))
            if [ "$total" -gt "$leader_cum" ]; then
              leader_cum=$total
              leader=$name
            fi
          done

          if [ -z "$leader" ]; then
            printf '{"text":"idle","tooltip":"no sustained disk I/O from any process right now"}\n'
            exit 0
          fi

          rate_r=$(( ''${tick_delta_r[$leader]:-0} / elapsed / 1000000 ))
          rate_w=$(( ''${tick_delta_w[$leader]:-0} / elapsed / 1000000 ))
          cum_r_mb=$(( ''${cum_r[$leader]:-0} / 1000000 ))
          cum_w_mb=$(( ''${cum_w[$leader]:-0} / 1000000 ))

          printf '{"text":"%s r%s|w%sMB (r%s|w%s MB/s)","tooltip":"%s: ~r%s|w%sMB sustained (decaying ~1/min), r%s|w%s MB/s this second - the current top disk I/O consumer"}\n' \
            "$leader" "$cum_r_mb" "$cum_w_mb" "$rate_r" "$rate_w" \
            "$leader" "$cum_r_mb" "$cum_w_mb" "$rate_r" "$rate_w"
        '';
      };

      hotspot-status = pkgs.writeShellApplication {
        name = "hotspot-status";
        runtimeInputs = with pkgs; [
          hostapd
          gawk
          findutils
        ];
        text = ''
          #!/usr/bin/env bash

          # Discover the radio interface rather than hardcoding it (eg.
          # "wlp2s0") - hostapd creates one control-socket file per active
          # radio under /run/hostapd, alongside its .hostapd.conf/.mac.allow/
          # .mac.deny files (which all have a dot, the socket doesn't).
          iface="$(find /run/hostapd -mindepth 1 -maxdepth 1 -type s -printf '%f\n' 2>/dev/null | head -1)"

          if [ -z "$iface" ]; then
            printf '{"text":"hotspot off","class":"normal"}\n'
            exit 0
          fi

          # Deliberately never reads/prints ssid[0] here - this shows up in
          # screenshots, and the network name isn't something to broadcast
          # in those. Channel + connected-device count is the useful part
          # for an at-a-glance status anyway.
          status="$(hostapd_cli -i "$iface" status 2>/dev/null)"
          state="$(awk -F= '/^state=/{print $2}' <<<"$status")"
          channel="$(awk -F= '/^channel=/{print $2}' <<<"$status")"
          num="$(awk -F= '/^num_sta\[0\]=/{print $2}' <<<"$status")"

          if [ "$state" != "ENABLED" ]; then
            printf '{"text":"hotspot: %s","class":"warning","tooltip":"hostapd (%s) state: %s"}\n' \
              "''${state:-unknown}" "$iface" "''${state:-unknown}"
            exit 0
          fi

          printf '{"text":"ch%s (%s)","class":"normal","tooltip":"hotspot on %s: channel %s, %s device(s) connected"}\n' \
            "''${channel:-?}" "''${num:-0}" "$iface" "''${channel:-?}" "''${num:-0}"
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
          # which pool's line to print - each pool is its own waybar module
          # (its own background pill, separated from the other pool) rather
          # than both crammed into one module's text.
          target_pool="''${1:?usage: io-load <zroot|wdc-blue>}"

          exec {lock_fd}<>"''${XDG_RUNTIME_DIR:-/tmp}/io-load-''${target_pool}.lock"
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
          # same counter iostat derives %util from. Fields 6/10 are sectors
          # read/written (always 512-byte units regardless of the device's
          # real sector size - kernel convention), used for MB/s. Restrict
          # to whole physical disks (sdX, nvmeXnY) - skip partitions, loop,
          # dm-, zram - so a saturated member of a mirror shows up directly
          # instead of being averaged away.
          declare -A before_ticks before_rsec before_wsec
          while read -r _ _ name ticks rsec wsec; do
            before_ticks["$name"]=$ticks
            before_rsec["$name"]=$rsec
            before_wsec["$name"]=$wsec
          done < <(awk '$3 ~ /^sd[a-z]+$/ || $3 ~ /^nvme[0-9]+n[0-9]+$/ {print $1, $2, $3, $13, $6, $10}' /proc/diskstats)

          sleep 1

          # Both pools shown at all times, fixed text every poll - picking a
          # single "busiest" pool/disk to display meant the label and its
          # width changed depending on which one happened to be busier,
          # which jumped the whole bar left of it every time it switched
          # (or went blank at 0%). Always showing both means there's never
          # anything to switch between, so the text is the same length on
          # every single poll.
          # Track one "busiest disk" per pool (by ticks/%util) and report
          # THAT disk's own byte counts alongside it - picking the %util
          # max and the MB/s max independently (as this used to) let them
          # come from two different mirror members (eg. zroot's mismatched
          # NVMe+SATA pair), so a disk mid-flush/stall could show 100%
          # ticks with near-zero bytes while the other member's real
          # throughput got reported next to it - the % and the MB/s never
          # describing the same disk, looking "unaligned".
          declare -A pool_best_pct pool_best_r pool_best_w
          for p in zroot wdc-blue; do
            pool_best_pct[$p]=-1
            pool_best_r[$p]=0
            pool_best_w[$p]=0
          done

          while read -r _ _ name ticks rsec wsec; do
            pool="''${pool_of[$name]:-}"
            [[ -v pool_best_pct[$pool] ]] || continue

            prev_ticks=''${before_ticks[$name]:-$ticks}
            pct=$(( (ticks - prev_ticks) / 10 ))
            [ "$pct" -gt 100 ] && pct=100

            prev_rsec=''${before_rsec[$name]:-$rsec}
            prev_wsec=''${before_wsec[$name]:-$wsec}
            # keep raw byte deltas (not pre-divided MB ints) here - only
            # the final chosen pool gets converted to a decimal MB/s figure
            # at the very end, via awk since bash can't do float division
            bytes_r=$(( (rsec - prev_rsec) * 512 ))
            bytes_w=$(( (wsec - prev_wsec) * 512 ))

            if [ "$pct" -gt "''${pool_best_pct[$pool]}" ]; then
              pool_best_pct[$pool]=$pct
              pool_best_r[$pool]=$bytes_r
              pool_best_w[$pool]=$bytes_w
            fi
          done < <(awk '$3 ~ /^sd[a-z]+$/ || $3 ~ /^nvme[0-9]+n[0-9]+$/ {print $1, $2, $3, $13, $6, $10}' /proc/diskstats)

          for p in zroot wdc-blue; do
            [ "''${pool_best_pct[$p]}" -lt 0 ] && pool_best_pct[$p]=0
          done

          pct_raw="''${pool_best_pct[$target_pool]}"
          bytes_r_raw="''${pool_best_r[$target_pool]}"
          bytes_w_raw="''${pool_best_w[$target_pool]}"
          mb_r="$(awk -v b="$bytes_r_raw" 'BEGIN{printf "%.1f", b/1000000}')"
          mb_w="$(awk -v b="$bytes_w_raw" 'BEGIN{printf "%.1f", b/1000000}')"

          class="normal"
          [ "$pct_raw" -ge 70 ] && class="warning"
          [ "$pct_raw" -ge 90 ] && class="critical"

          printf '{"text":"%s%% %s r%s|w%s mb/s","class":"%s","tooltip":"%s: %s%% util, %smb/s read, %smb/s write"}\n' \
            "$pct_raw" "$target_pool" "$mb_r" "$mb_w" "$class" "$target_pool" "$pct_raw" "$mb_r" "$mb_w"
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
        # one definition, used for both the modules-left and modules-right
        # instance - "clock#right" is waybar's syntax for a second instance
        # of the same module type, and becomes CSS selector "#clock.right"
        # (see mkModuleClassName) so the two can be styled differently
        # (only the right instance needs a left-side divider, and vice
        # versa) without duplicating this whole config block.
        clockSettings = {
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
          interval = 1;
          tooltip-format = "<tt><small>{calendar}</small></tt>";
        };
      in
      {
        output = [ (lib.head displays).display_name_output ];

        battery = lib.mkIf config.custom.battery.enable {
          format = "{capacity}%";
          format-charging = "{capacity}%";
          states = {
            critical = 20;
          };
          tooltip = false;
        };
        "battery#icon" = lib.mkIf config.custom.battery.enable {
          format = "{icon}";
          format-icons = [
            ""
            ""
            ""
            ""
            ""
          ];
          format-charging = "";
          tooltip = false;
        };

        clock = clockSettings;
        "clock#right" = clockSettings;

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

        "custom/brightness-ddc" = {
          format = "{}%";
          interval = 10;
          exec = "${lib.getExe config.custom.shell.packages.brightness-ddc} get";
          on-click-right = "${lib.getExe config.custom.shell.packages.brightness-ddc} set 100";
          on-click = "${lib.getExe config.custom.shell.packages.brightness-ddc} set 0";
          on-click-middle = "${lib.getExe config.custom.shell.packages.brightness-ddc} toggle";
          on-scroll-down = "${lib.getExe config.custom.shell.packages.brightness-ddc} down 20";
          on-scroll-up = "${lib.getExe config.custom.shell.packages.brightness-ddc} up 20";
          tooltip = false;
        };
        "custom/brightness-ddc-icon" = {
          format = "󰃠";
          tooltip = false;
        };

        "custom/io-zroot" = {
          format = "{}";
          interval = 1;
          return-type = "json";
          exec = "${lib.getExe config.custom.shell.packages.io-load} zroot";
        };
        # the icon is its own module, glued right against its info module
        # with zero gap - GTK can't put a CSS border between two halves of
        # one label's text, so a real (non-text) divider line between the
        # info and the icon needs an actual widget boundary there instead.
        "custom/io-zroot-icon" = {
          format = "󰋊";
          tooltip = false;
        };
        "custom/io-wdc-blue" = {
          format = "{}";
          interval = 1;
          return-type = "json";
          exec = "${lib.getExe config.custom.shell.packages.io-load} wdc-blue";
        };
        "custom/io-wdc-blue-icon" = {
          format = "󰋊";
          tooltip = false;
        };
        "custom/io-culprit" = {
          format = "{}";
          interval = 1;
          return-type = "json";
          exec = "${lib.getExe config.custom.shell.packages.io-culprit}";
        };
        "custom/io-culprit-icon" = {
          format = "󰋊";
          tooltip = false;
        };


        idle_inhibitor = lib.mkIf cfg.idle-inhibitor {
          format = "{icon}";
          format-icons = {
            activated = alertSpan "";
            deactivated = "";
          };
        };

        "custom/hotspot" = {
          format = "{}";
          interval = 5;
          return-type = "json";
          exec = "${lib.getExe config.custom.shell.packages.hotspot-status}";
        };
        "custom/hotspot-icon" = {
          format = "󰀂";
          tooltip = false;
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
          "network#icon"
          "custom/hotspot"
          "custom/hotspot-icon"
          "custom/brightness-ddc"
          "custom/brightness-ddc-icon"
          "tray"
        ] ++ (lib.optional cfg.idle-inhibitor "idle_inhibitor") ++ [  ];

        tray = { };

        modules-right =
          [
            "hyprland/window"
            "custom/io-culprit"
            "custom/io-culprit-icon"
            "custom/io-zroot"
            "custom/io-zroot-icon"
            "custom/io-wdc-blue"
            "custom/io-wdc-blue-icon"
          ]
          ++ (lib.optionals config.custom.battery.enable [ "battery" "battery#icon" ])
          ++ [ "clock#right" ];

        network =
          {
            format-disconnected = alertSpan "Offline";
            tooltip = false;
          }
          // (
            if config.custom.wifi.enable then
              {
                # a plain "format" applies regardless of which connection
                # type is actually live - this host is wired (eno1), wifi
                # unmanaged/unused, so {essid} was always empty: icon with
                # nothing after it. format-wifi/format-ethernet let waybar
                # pick the right one for whatever's actually connected.
                format-wifi = "{essid}";
                format-ethernet = "{ifname}";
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

        "network#icon" =
          {
            format-disconnected = alertSpan "󰖪";
            tooltip = false;
          }
          // (
            if config.custom.wifi.enable then
              {
                format-wifi = "";
                format-ethernet = "󰈀";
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
              let
                # "clock#right" is waybar's own syntax for a second instance
                # of the same module type, and it renders as CSS id "#clock"
                # plus class ".right" - not a literal second "#" in the
                # selector - so that suffix needs splitting off before the
                # usual hyprland/-prefix and "/" mangling, not run through it.
                parts = lib.splitString "#" mod;
                base = lib.head parts;
                cls = if lib.length parts > 1 then lib.elemAt parts 1 else null;
                idPart = lib.replaceStrings
                  [
                    "hyprland/"
                    "/"
                  ]
                  [
                    ""
                    "-"
                  ]
                  base;
              in
              "#${idPart}" + lib.optionalString (cls != null) ".${cls}";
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


                ${mkModuleClassName "memory"},
                ${mkModuleClassName "temperature"},
                ${mkModuleClassName "cpu"},
                ${mkModuleClassName "tray"},
                ${mkModuleClassName "idle_inhibitor"} {
                  /* each gets its own background "pill" - a comma-separated
                     selector list applies these declarations to each
                     module independently, not one box spanning all of
                     them. As plain text these blended into the window
                     title/clock/each other on either side. */
                  background: rgba(255, 255, 255, 0.08);
                  border: 1px solid rgba(255, 255, 255, 0.15);
                  border-radius: 4px;
                  padding-left: 10px;
                  padding-right: 10px;
                  margin-left: 4px;
                  margin-right: 4px;
                }

                /* every icon-bearing module got split into two adjacent
                   modules (info + "-icon"/"#icon" companion) so the divider
                   between the info and the icon can be a real border
                   instead of a separator character - left half keeps the
                   pill's left edge, right half (the icon) keeps the right
                   edge, and they sit flush against each other (no gap) so
                   together they still read as one pill, just with a
                   distinct border-left on the right half acting as the
                   visible divider line. */
                ${mkModuleClassName "network"},
                ${mkModuleClassName "custom/hotspot"},
                ${mkModuleClassName "custom/brightness-ddc"},
                ${mkModuleClassName "battery"},
                ${mkModuleClassName "custom/io-zroot"},
                ${mkModuleClassName "custom/io-wdc-blue"},
                ${mkModuleClassName "custom/io-culprit"} {
                  background: rgba(255, 255, 255, 0.08);
                  border: 1px solid rgba(255, 255, 255, 0.15);
                  border-right: none;
                  border-top-right-radius: 0;
                  border-bottom-right-radius: 0;
                  border-top-left-radius: 4px;
                  border-bottom-left-radius: 4px;
                  padding-left: 10px;
                  padding-right: 6px;
                  margin-left: 4px;
                  margin-right: 0;
                }

                ${mkModuleClassName "network#icon"},
                ${mkModuleClassName "custom/hotspot-icon"},
                ${mkModuleClassName "custom/brightness-ddc-icon"},
                ${mkModuleClassName "battery#icon"},
                ${mkModuleClassName "custom/io-zroot-icon"},
                ${mkModuleClassName "custom/io-wdc-blue-icon"},
                ${mkModuleClassName "custom/io-culprit-icon"} {
                  background: rgba(255, 255, 255, 0.08);
                  border: 1px solid rgba(255, 255, 255, 0.15);
                  border-top-left-radius: 0;
                  border-bottom-left-radius: 0;
                  border-top-right-radius: 4px;
                  border-bottom-right-radius: 4px;
                  padding-left: 8px;
                  padding-right: 10px;
                  margin-left: 0;
                  margin-right: 4px;
                }

                ${mkModuleClassName "custom/io-zroot"}.warning,
                ${mkModuleClassName "custom/io-wdc-blue"}.warning {
                  color: {{color3}};
                }
                ${mkModuleClassName "custom/io-zroot"}.critical,
                ${mkModuleClassName "custom/io-wdc-blue"}.critical {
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
                ''
              +
                # Comes after the outermost-module block above (which also
                # targets bare "#clock", since clock is head-of-left) so
                # these win for every property they set. Only inward-facing
                # sides get a divider - the left (modules-left) instance's
                # outward/screen-edge side is its left, so only its right
                # gets a border+padding; the right (modules-right,
                # "clock#right") instance is the mirror image. "#clock" on
                # its own would match *both* instances (CSS ids don't care
                # about extra classes), so the right instance needs its own
                # more-specific "#clock.right" rule to flip which side gets
                # the divider instead of inheriting the left instance's.
                ''
                  ${mkModuleClassName "clock"} {
                    /* thin edge, not the boxed/background "pill" look the
                       other modules get - keeps clock plain but still
                       clearly separated from whatever pill sits next to it */
                    padding-left: 0;
                    padding-right: 12px;
                    margin-left: ${margin};
                    margin-right: ${margin};
                    border-left: none;
                    border-right: 2px solid rgba(255, 255, 255, 0.35);
                  }
                  ${mkModuleClassName "clock#right"} {
                    padding-left: 12px;
                    padding-right: 0;
                    margin-left: ${margin};
                    margin-right: ${margin};
                    border-left: 2px solid rgba(255, 255, 255, 0.35);
                    border-right: none;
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
