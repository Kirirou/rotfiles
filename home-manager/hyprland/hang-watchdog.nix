{ lib, pkgs, ... }:
let
  hyprctl = lib.getExe' pkgs.hyprland "hyprctl";
  timeout = lib.getExe' pkgs.coreutils "timeout";
  logger = "${pkgs.util-linux}/bin/logger";
  state-file = ''"''${XDG_RUNTIME_DIR:-/tmp}/hypr-hang-watchdog.state"'';
  # threshold is in units of the timer's poll interval (below) - 3 misses
  # at 10s apart means the compositor has to stay unresponsive for ~20-30s
  # before a full diagnostic dump fires, so a single slow/busy poll doesn't
  # trigger one.
  dump-threshold = 3;
in
{
  # A freeze where input and video both died but audio kept playing for a
  # while (confirmed 2026-12-25, likely an nvidia-drm flip-event hang - see
  # the matching "Flip event timeout on head 0" WARNING from 2026-12-20)
  # left nothing in the kernel log describing what the compositor was
  # actually doing when it wedged - only silence until the hard reset. This
  # polls hyprctl's responsiveness on a timer and, once it's been
  # unresponsive for a few consecutive polls (not just one slow one), dumps
  # task/GPU/load state to the journal so there's an actual timeline to
  # read afterward instead of just a gap. Deliberately log-only, never
  # auto-reboots - a false positive here costs nothing, an unwanted reboot
  # could.
  systemd.user.services.hypr-hang-watchdog = {
    Unit = {
      Description = "Detect a wedged Hyprland compositor and log diagnostics";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.writeShellScript "hypr-hang-watchdog" ''
        fails=$(cat ${state-file} 2>/dev/null || echo 0)

        if ${timeout} 3 ${hyprctl} monitors -j >/dev/null 2>&1; then
          if [ "$fails" -ge ${toString dump-threshold} ]; then
            ${logger} -t hypr-hang-watchdog "recovered after ''${fails} unanswered polls"
          fi
          echo 0 > ${state-file}
          exit 0
        fi

        fails=$(( fails + 1 ))
        echo "$fails" > ${state-file}

        if [ "$fails" -lt ${toString dump-threshold} ]; then
          ${logger} -t hypr-hang-watchdog "hyprctl unresponsive (miss ''${fails}/${toString dump-threshold})"
          exit 0
        fi

        if [ "$fails" -eq ${toString dump-threshold} ]; then
          ${logger} -t hypr-hang-watchdog "hyprctl unresponsive for ''${fails} consecutive polls - dumping diagnostics"
          ${timeout} 3 nvidia-smi -q 2>&1 | ${logger} -t hypr-hang-watchdog
          ps -eo pid,stat,wchan:32,pcpu,pmem,comm --sort=-pcpu 2>&1 | head -25 | ${logger} -t hypr-hang-watchdog
          cat /proc/loadavg 2>&1 | ${logger} -t hypr-hang-watchdog
          free -h 2>&1 | ${logger} -t hypr-hang-watchdog
        else
          ${logger} -t hypr-hang-watchdog "still unresponsive (miss ''${fails})"
        fi
      ''}";
    };
  };

  systemd.user.timers.hypr-hang-watchdog = {
    Unit.Description = "Poll Hyprland responsiveness periodically";
    Timer = {
      OnActiveSec = "10s";
      OnUnitActiveSec = "10s";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
