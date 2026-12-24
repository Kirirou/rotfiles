{
  pkgs,
  user,
  lib,
  config,
  ...
}: let
  # Flip to false (nsw + reboot) before a gaming session to free cores 4-5
  # for general use - isolcpus pulls them out of the scheduler's
  # load-balancing domain entirely, so a broad taskset mask that merely
  # *includes* 4-5 never actually gets threads migrated there while this
  # is on (confirmed live: taskset -c 0-5 on a game left cores 4-5 at
  # ~1-3% while 0-3 carried the whole load). Flip back to true before
  # doing audio work again, since this is what makes REAPER/pipewire
  # xrun-proof.
  rtIsolationEnabled = false;
in {
  config = {
    # Pipewire/wireplumber below are pinned to CPU 5 via AllowedCPUs, but
    # that's only a soft affinity hint - the general scheduler can still
    # put other work on CPU 5, contending with the realtime audio thread.
    # isolcpus pulls CPUs 4-5 out of the default SMP scheduling domain (only
    # processes explicitly affined to them, like pipewire and REAPER below,
    # will run there); nohz_full/rcu_nocbs stop timer ticks and RCU
    # callbacks from interrupting them too. This makes the audio isolation
    # an actual guarantee instead of a hint the scheduler can ignore.
    #
    # Core 4 is included alongside 5 because REAPER (see
    # home-manager/programs/reaper.nix's "5reaper") only gets a soft
    # `taskset -c 4-5`, not a single-core pin - its own audio engine thread
    # can land on either core. Isolating only 5 protected pipewire but left
    # REAPER's thread exposed to contention whenever the scheduler happened
    # to place it on 4, which is still open to everything else on the
    # system (confirmed: xruns during a full streaming+tracking pipeline
    # even with 5reaper in use).
    boot.kernelParams = lib.mkIf rtIsolationEnabled [ "isolcpus=4,5" "nohz_full=4,5" "rcu_nocbs=4,5" ];

    # setup pipewire for audio
    security.rtkit.enable = true;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      # jack.enable = true; # deprecated, because it introduces global impurity via `LD_LIBRARY_PATH`. Use the `pw-jack` wrapper from `pipewire.jack` where necessary instead.
    };
    services.pulseaudio.enable = false;

    # Highest io.weight slice for the whole realtime audio path - not just
    # the pipewire daemon, but anything doing audio-critical work (REAPER
    # itself included - a stalled sample load in REAPER is just as audible
    # as pipewire stalling). io.weight only does anything once BFQ is the
    # active scheduler on the relevant drives (see boot.kernelPatches in
    # hosts/desktop/hardware.nix and the scheduler-selection service
    # below) - without BFQ, this is inert and the kernel just ignores it.
    systemd.slices.realtime-audio = {
      description = "Realtime audio path - highest IO priority";
      sliceConfig = {
        IOWeight = 10000; # max
      };
    };

    systemd.user.services.pipewire.serviceConfig = {
      AllowedCPUs = lib.mkIf rtIsolationEnabled "4-5";
      Slice = "realtime-audio.slice";
      # Best-effort IOSchedulingClass at the highest priority (0) - realtime
      # class needs CAP_SYS_ADMIN, which a user service doesn't have by
      # default. This still jumps the block I/O queue ahead of normal
      # processes (eg. a bulk rsync/zfs send) if pipewire ever does touch
      # disk, without granting extra privileges to get there.
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 0;
    };
    systemd.user.services.wireplumber.serviceConfig = {
      AllowedCPUs = lib.mkIf rtIsolationEnabled "4-5";
      Slice = "realtime-audio.slice";
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 0;
    };
    systemd.user.services.pipewire-pulse.serviceConfig = {
      AllowedCPUs = lib.mkIf rtIsolationEnabled "4-5";
      Slice = "realtime-audio.slice";
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 0;
    };

    # BFQ is cgroup-weight-aware (none/mq-deadline/kyber aren't) - without
    # this, systemd.slices.realtime-audio's IOWeight above does nothing.
    # Applies to every real block device (not just zroot) since REAPER
    # streams sample libraries off wdc-blue too.
    systemd.services.bfq-scheduler-all-disks = {
      description = "Use the BFQ IO scheduler everywhere, for cgroup io.weight support";
      wantedBy = [ "multi-user.target" ];
      after = [ "sysinit.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.writeShellScript "bfq-scheduler-all-disks" ''
          for q in /sys/block/sd*/queue /sys/block/nvme*n*/queue; do
            [ -f "$q/scheduler" ] && echo bfq > "$q/scheduler" 2>/dev/null || true
          done
        ''}";
      };
    };

    # CPU isolation (isolcpus) only stops other *processes* landing on cores
    # 4-5 - hardware interrupts are routed independently and still default
    # to every core (mask 3f = cores 0-5). Without this, disk/USB
    # controller IRQs (nvme, ahci, xhci) can still land on and interrupt
    # the isolated audio cores - xhci in particular matters if the audio
    # interface is USB. Pin them to cores 0-3 (mask 0f) instead, at boot.
    systemd.services.irq-affinity-exclude-audio-core = {
      enable = rtIsolationEnabled;
      description = "Keep disk/USB controller IRQs off the isolated audio cores (4-5)";
      wantedBy = [ "multi-user.target" ];
      after = [ "sysinit.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.writeShellScript "irq-affinity-exclude-audio-core" ''
          while IFS= read -r line; do
            irq="${"\${line%%:*}"}"
            irq="${"\${irq// /}"}"
            echo 0f > "/proc/irq/$irq/smp_affinity" 2>/dev/null || true
          done < <(grep -E "nvme|ahci|xhci_hcd" /proc/interrupts)
        ''}";
      };
    };

    # isolcpus keeps the scheduler off cores 4-5, but the idle driver still
    # parks them in deep C-states between wakeups (pipewire's ~10.6ms
    # quantum=512 @ 48kHz, and REAPER's own audio callback on whichever of
    # 4/5 it lands on) - exit latency from those states is the kind of
    # unpredictable spike that causes an xrun specifically under load, when
    # something else on the system is also waking up cores around the same
    # time. Disable every C-state past C1 on both isolated cores, so
    # neither sleeps deep enough to matter. Costs a few idle watts on two
    # cores - cheap next to the RT kernel/isolcpus cost already paid.
    systemd.services.disable-deep-cstates-audio-core = {
      enable = rtIsolationEnabled;
      description = "Keep the isolated audio cores (4-5) out of deep C-states";
      wantedBy = [ "multi-user.target" ];
      after = [ "sysinit.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.writeShellScript "disable-deep-cstates-audio-core" ''
          for state in /sys/devices/system/cpu/cpu{4,5}/cpuidle/state*/disable; do
            [ "$(basename "$(dirname "$state")")" = "state0" ] && continue
            [ "$(basename "$(dirname "$state")")" = "state1" ] && continue
            echo 1 > "$state" 2>/dev/null || true
          done
        ''}";
      };
    };
    security.pam.loginLimits = [
      { domain = "${user}"; type = "-"; item = "rtprio"; value = "95"; }
      { domain = "${user}"; type = "-"; item = "memlock"; value = "unlimited"; }
      { domain = "${user}"; type = "-"; item = "nice"; value = "-20"; }
    ];
    services.pipewire.extraConfig.pipewire."91-rt-affinity" = lib.mkIf rtIsolationEnabled {
      context.properties = {
        "cpu.affinity" = "5";
      };
    };
    services.pipewire.extraConfig.pipewire."92-low-latency" = {
      "context.properties" = {
        "default.clock.rate" = 48000;
        "default.clock.allowed-rates" = [ 48000 ];
        "default.clock.quantum" = 512;
        "default.clock.min-quantum" = 512;
        "default.clock.max-quantum" = 512;
      };
    };
    musnix = {
      enable = true;
      rtcqs.enable = true;
      kernel.realtime = true;
      das_watchdog.enable = true;
      rtirq = {
        enable = true;
        nameList = "xhci snd";
      };
    };
    users.users.${user} = {
      extraGroups = ["jackaudio" "audio" ];
    };
    hm.systemd.user.sessionVariables = {
      LD_LIBRARY_PATH = "${pkgs.pipewire.jack}/lib";
    };
    hm.wayland.windowManager.hyprland.settings.env = [
      { _args = ["LD_LIBRARY_PATH" "${pkgs.pipewire.jack}/lib"]; }
    ];

    # The CPU/scheduling protections above guard against *starvation*
    # (something else stealing the isolated core). They don't catch the
    # other failure mode: pipewire-pulse alive, RT-priority, visibly
    # running - but livelocked and never servicing its own IPC socket
    # (confirmed 2026-11-12: survived SIGTERM, only SIGKILL worked). A
    # CPU-hog watchdog like das_watchdog wouldn't trigger on that, since
    # it wasn't pegged at 100% the whole time, just unresponsive. Poll the
    # actual symptom (can pactl get an answer at all) instead, and recover
    # with a raw signal rather than `systemctl`/D-Bus - that path was
    # itself sluggish during the incident, same root contention.
    systemd.user.services.pipewire-pulse-watchdog = {
      enable = false; # temporarily disable as it killed the audio if it hang for more than 3 seconds when system load caused delayes up to and beyond 10 seconds
      description = "Force-restart pipewire-pulse if it stops answering its own socket";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.writeShellScript "pipewire-pulse-watchdog" ''
          if ! ${lib.getExe' pkgs.coreutils "timeout"} 3 ${lib.getExe' pkgs.pulseaudio "pactl"} info >/dev/null 2>&1; then
            ${pkgs.util-linux}/bin/logger "pipewire-pulse-watchdog: pactl unresponsive, force-killing pipewire-pulse for respawn"
            ${pkgs.procps}/bin/pkill -9 -x pipewire-pulse || true
            # The server recovers on its own (systemd respawns it), but any
            # client that already had a stream open against the killed
            # instance (browsers especially) won't notice and recreate it -
            # that's what actually shows up as "audio stuck". Surface this
            # immediately instead of leaving it to be discovered later, so
            # the affected app can just be reloaded/restarted right away.
            ${lib.getExe' pkgs.libnotify "notify-send"} -u critical "Audio server restarted" \
              "pipewire-pulse was unresponsive and got force-restarted. Reload/restart any app with stuck audio (browser tabs especially)."
          fi
        ''}";
      };
    };
    systemd.user.timers.pipewire-pulse-watchdog = {
      description = "Check pipewire-pulse responsiveness periodically";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnActiveSec = "30s";
        OnUnitActiveSec = "30s";
      };
    };

    custom.persist.home = {
      directories = [
        ".config/rncbc.org"
        ".local/share/easyeffects"
        ".config/easyeffects"
      ];
      # EasyEffects is Qt6/QML now (confirmed via ldd - Qt6Quick/Widgets,
      # KF6BreezeIcons, qqc2-desktop-style, no GTK4/libadwaita left), and
      # dropped GSettings/dconf entirely - there's no schema shipped in the
      # package anymore, so the dconf "use-dark-theme" key in
      # home-manager/programs/gtk.nix never did anything. The actual
      # Preferences -> Style -> Window -> Color Scheme pick is a QSettings
      # file at the *default* per-app path, a flat ~/.config/easyeffectsrc
      # sibling to the easyeffects/ directory above - not covered by any
      # persisted path, so it got wiped every boot and reset to the
      # compiled-in default (Breeze Classic/white).
      files = [ ".config/easyeffectsrc" ];
    };
    environment.systemPackages = with pkgs; [
      sox
      alsa-lib
      alsa-utils
      pavucontrol
      crosspipe
      easyeffects
      pulseaudio
      qjackctl
      qpwgraph
      vmpk
      rnnoise
      rnnoise-plugin
      pipewire.jack
    ];
    # easyeffects rnnoise preset
    hm.home.file.".config/easyeffects/input/rnnoise.json".text = builtins.toJSON {
      input = {
        blocklist = [];
        plugins_order = ["rnnoise"];
        rnnoise = {
          bypass = false;
          enable-va = true;
          input-gain = 0.0;
          model-name = "";
          model-path = "";
          output-gain = 0.0;
          release-time = 20.0;
          vad-thres = 50.0;
        };
      };
    };
  };
}
