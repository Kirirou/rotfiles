{
  config,
  pkgs,
  lib,
  user,
  ...
}:
{
  config = lib.mkIf config.custom.steam.enable {
    programs.steam = {
      enable = true;
      package = pkgs.steam.override {
        extraProfile = "export SDL_VIDEODRIVER=x11";
      };
      fontPackages = with pkgs; [
          monocraft
          noto-fonts
          noto-fonts-cjk-sans
          noto-fonts-cjk-serif
          noto-fonts-color-emoji
          corefonts
          liberation_ttf
          liberation-sans-narrow
          vista-fonts
          carlito
          caladea
          gelasio
          kochi-substitute
          kochi-substitute-naga10
          ipafont
          ipaexfont
          migmix
          migu
          hanazono
          ricty
          takao
          jigmo
          rictydiminished-with-firacode
          wqy_zenhei
      ] ++ config.hm.custom.fonts.packages;
      remotePlay.openFirewall = true; # Open ports in the firewall for Steam Remote Play
      dedicatedServer.openFirewall = true; # Open ports in the firewall for Source Dedicated Server
      gamescopeSession.enable = true;
      localNetworkGameTransfers.openFirewall = true; # Open ports in the firewall for Steam Local Network Game Transfers
    };
    # environment.variables = # DOESN'T WORK
    # let
    #   additionalPackages = with pkgs; [
    #     libcxx
    #     libcxxrt
    #     libunwind
    #   ];
    # in
    # {
    #   LD_LIBRARY_PATH = "${pkgs.lib.makeLibraryPath additionalPackages}:$LD_LIBRARY_PATH";
    # };
    environment.systemPackages = with pkgs; let
      libunwind-relinked = pkgs.libunwind.overrideAttrs (oldAttrs: rec{
        name = "libunwind-relinked";
        postInstall = oldAttrs.postInstall + ''
          cp $out/lib/libunwind.so $out/lib/libunwind.so.1
        '';
      });
    in [
      steam
      steamcmd
      gamescope
      gamemode
      mangohud
      evsieve

      (pkgs.makeDesktopItem {
        name = "steam-minimal-runtime";
        exec = "${pkgs.lib.getExe pkgs.steam} -cef-disable-gpu-compositing -cef-disable-gpu steam://open/minigameslist %U";
        desktopName = "Steam Minimal (Runtime)";
        icon = "${pkgs.steam}/share/icons/hicolor/16x16/apps/steam.png";
      })

      # NOMM (Nuclear Option Mod Manager) ships only as an AppImage (see
      # custom.persist.home.directories in nixos/default.nix for why it
      # lives under ~/Applications instead of nixpkgs - it's a third-party
      # community tool, not packaged) - this just gives it a launcher entry
      # so it shows up like any other installed app instead of needing a
      # terminal + the full path every time.
      (pkgs.makeDesktopItem {
        name = "nomm";
        exec = "/home/${user}/Applications/NOMM.AppImage";
        desktopName = "Nuclear Option Mod Manager";
        categories = [ "Game" ];
      })
      (pkgs.writeShellApplication {
        name = "steam-minimal-runtime";
        text = ''
            ${pkgs.lib.getExe pkgs.steam} -cef-disable-gpu-compositing -cef-disable-gpu steam://open/minigameslist %U
        '';
      })

      # The X52 H.O.T.A.S. stick half has a faulty connector cable, so the
      # Playmax Phantom Hawk stands in as the stick while the X52's throttle
      # unit is used on its own over USB. Games (Nuclear Option included)
      # only read one "active" joystick at a time, so this merges both into
      # one virtual device via evsieve. Confirmed via `evtest` that the two
      # devices collide directly on ABS_X/Y/RX/RY/HAT0X/HAT0Y and
      # BTN_TRIGGER..BTN_BASE6 (same codes, both report them) - the
      # throttle's copies of those get shifted onto unused axis/button
      # codes before merging so nothing fights over the same input. Use as
      # a Steam launch option: `no-hotas-wrapper %command%`.
      (pkgs.writeShellApplication {
        name = "no-hotas-wrapper";
        runtimeInputs = [ pkgs.evsieve ];
        text = ''
          # Baked in here rather than left for the Steam launch option to set,
          # since "no-hotas-wrapper WINEDLLOVERRIDES=... %command%" silently
          # breaks the launch entirely: shell env-var-prefix syntax
          # ("VAR=val cmd") only applies when the assignment is the first
          # token before the command, so once a wrapper precedes it,
          # WINEDLLOVERRIDES=... stops being an environment assignment and
          # becomes a literal argument to this script instead - "$@" then
          # contains it as a normal arg, and `exec "$@"` fails trying to run
          # a program literally named "WINEDLLOVERRIDES=winhttp.dll=n,b"
          # (confirmed live: broke the launch both via Steam and via NOMM,
          # since NOMM launches through this same Steam launch-options
          # string). Exporting it here means Launch Options only ever need
          # to be "no-hotas-wrapper %command%", no ordering to get wrong.
          export WINEDLLOVERRIDES="winhttp.dll=n,b"

          STICK="/dev/input/by-id/usb-11ff_PC_Game_Controller-event-joystick"
          THROTTLE="/dev/input/by-id/usb-Logitech_X52_H.O.T.A.S.-event-joystick"

          LOG="$HOME/.local/state/no-hotas/evsieve.log"
          mkdir -p "$(dirname "$LOG")"

          evsieve \
            --input "$STICK" domain=stick grab \
            --input "$THROTTLE" domain=throttle grab \
            --map abs:x@throttle     abs:%8 \
            --map abs:y@throttle     abs:%9 \
            --map abs:rx@throttle    abs:%10 \
            --map abs:ry@throttle    abs:%26 \
            --map abs:hat0x@throttle abs:%18 \
            --map abs:hat0y@throttle abs:%19 \
            --map btn:trigger@throttle btn:%722 \
            --map btn:thumb@throttle   btn:%723 \
            --map btn:thumb2@throttle  btn:%724 \
            --map btn:top@throttle     btn:%725 \
            --map btn:top2@throttle    btn:%726 \
            --map btn:pinkie@throttle  btn:%727 \
            --map btn:base@throttle    btn:%728 \
            --map btn:base2@throttle   btn:%729 \
            --map btn:base3@throttle   btn:%730 \
            --map btn:base4@throttle   btn:%731 \
            --map btn:base5@throttle   btn:%732 \
            --map btn:base6@throttle   btn:%733 \
            --output name="X52-PhantomHawk-Combined" \
            >"$LOG" 2>&1 &
          EVSIEVE_PID=$!

          # shellcheck disable=SC2329 # only called indirectly, via the trap below
          cleanup() { kill "$EVSIEVE_PID" 2>/dev/null || true; }
          trap cleanup EXIT

          sleep 1
          # Deliberately not `exec "$@"`: exec replaces this script's own
          # process image, which means the EXIT trap above never fires (it
          # only fires on normal shell exit, not image replacement) - that
          # left evsieve running forever as a child of Steam's own `reaper`
          # process (the thing "$@" ultimately execs into), which blocks
          # reaper from ever seeing all its children exit and makes Steam
          # show the game as "Running" indefinitely after it's actually
          # closed (confirmed live: reaper stuck sleeping, still holding
          # the real HOTAS devices grabbed, until evsieve was killed by
          # hand). Running "$@" as a plain child keeps evsieve as this
          # script's own child instead of reaper's, so the trap correctly
          # kills it the moment the game (and reaper) actually exit.
          "$@"
          GAME_EXIT=$?
          exit "$GAME_EXIT"
        '';
      })

      # steamcmd
      # steam-tui
      gcc
      cxxtools
      libcxx
      # libcxxrt
      libunwind-relinked
      libgcc
      openssl
      nghttp2
      rtmpdump
      libpsl
      curl
      krb5
      keyutils
      # path-of-building
      ckan
    ];
    # fileSystems."/md/wckan" = {
    #   device = "wdc-blue/ckan";
    #   fsType = "zfs";
    #   neededForBoot = false;
    #   options = ["defaults" "mode=777"];
    # };
    # fileSystems."/md/zckan" = {
    #   device = "/dev/zvol/zroot/ckan";
    #   fsType = "ext4";
    #   neededForBoot = false;
    #   options = ["defaults"];
    # };
    # fileSystems."/md/ramdisk" = {
    #   device = "tmpfs";
    #   fsType = "tmpfs";
    #   options = ["defaults" "size=48G" "mode=777"];
    #   neededForBoot = false;
    # };

    boot.kernel.sysctl."kernel.yama.ptrace_scope" = 0;

    networking.firewall = {
      allowedUDPPorts = [ 11573 ];
      allowedTCPPorts = [ 11573 ];
    };


    # Its own dataset (zroot/steam) rather than living inside zroot/persist:
    # ~495GB of this is game installs/Proton/runtime containers/caches, all
    # fully regenerable from Steam's own servers - no reason for it to be
    # part of what gets backed up off-pool. It still gets local snapshots
    # (see services.sanoid in nixos/zfs.nix) for protection against an
    # accidental delete, just not replicated anywhere else.
    fileSystems."/home/${user}/.local/share/Steam" = {
      device = "zroot/steam";
      fsType = "zfs";
      neededForBoot = false;
    };

    custom.persist = {
      home.directories = [
        ".config/mangohud"
        ".steam"
        ".paradoxlauncher"
        ".local/share/Paradox Interactive"
        ".local/share/Space Station 14"
        # NOMM's real state (settings + installed-mod manifest) - ~/.nomm
        # is separate and just extracted native libraries (Compose
        # Multiplatform runtime), pure regenerable cache, see hm.custom
        # .persist.home.cache below instead.
        ".local/share/NOMM"
      ];
    };

    # NixOS-level custom.persist has no wired "cache" (non-snapshotted)
    # destination (see nixos/impermanence.nix - only hm.custom.persist.home
    # .cache feeds /persist/cache), hence reaching into the home-manager
    # namespace here same as nixos/nix.nix does for its own cache dirs.
    hm.custom.persist.home.cache = [ ".nomm" ];
  };
}
