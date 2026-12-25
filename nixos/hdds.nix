{ lib, config, pkgs, user, ... }:
let
  cfg = config.custom.hdds;
  home-dir = config.hm.home.homeDirectory;
  wdc-data-mountpoint = "/md/wdc-data";
  wdc-data-dataset = "wdc-blue/data";
  wdc-okii-mountpoint = "/md/wdc-okii";
  wdc-okii-dataset = "wdc-blue/okii";
  backup-gold-pool = "backup-gold";
in {
  config = lib.mkIf cfg.enable {
    # non os zfs disks
    boot.zfs.extraPools = [
      (lib.optionalString cfg.wdc1tb "wdc-blue")
    ];
    boot.kernelModules = [ "brd" ];
    # zfs_arc_max is set once, via kernel param, in nixos/zfs.nix - it used
    # to also be (redundantly and inconsistently, 48GiB vs that file's
    # 16GiB) set here via modprobe config. The kernel param wins in
    # practice, so this was pure dead weight that just made it unclear
    # which value actually applied.
    boot.extraModprobeConfig = ''
      options brd rd_nr=1 rd_size=41943040
    '';

    services = {
      sanoid = lib.mkIf config.custom.zfs.snapshots {
        enable = true;

        datasets = {
          ${wdc-data-dataset} = lib.mkIf cfg.wdc1tb {
            hourly = 24;
            daily = 31;
            weekly = 7;
            monthly = 1;
          };
          ${wdc-okii-dataset} = lib.mkIf cfg.wdc1tb {
            hourly = 12;
            daily = 14;
            weekly = 2;
            monthly = 1;
          };
        };
      };
    };

    # opportunistic backup of wdc-blue onto the spare WD Gold: it's the
    # drive that intermittently fails to enumerate at boot, so this never
    # keeps the pool imported - it tries, syncs if the drive showed up,
    # exports again, and just no-ops otherwise until the next scheduled try
    systemd.services.backup-gold-sync = lib.mkIf cfg.wdc1tb {
      description = "Opportunistically sync wdc-blue to backup-gold if present";
      path = [ config.boot.zfs.package pkgs.sanoid ];
      serviceConfig = {
        Type = "oneshot";
        Nice = 15;
        IOSchedulingClass = "idle";
      };
      script = ''
        set -uo pipefail

        # `zpool import` fails both when the pool is genuinely absent AND
        # when it's already imported (eg. someone imported it by hand) -
        # treating every failure as "absent" meant an already-imported
        # pool got silently skipped instead of synced. Check for that case
        # first instead of relying on the exit code of the import attempt.
        if ! zpool list -H ${backup-gold-pool} >/dev/null 2>&1; then
          if ! zpool import ${backup-gold-pool} 2>&1; then
            echo "backup-gold: drive not present or import failed, skipping (will retry next scheduled run)"
            exit 0
          fi
        fi

        trap 'zpool export ${backup-gold-pool} 2>/dev/null || true' EXIT

        echo "backup-gold: drive present, starting sync"
        # Sync the two managed datasets explicitly rather than
        # `--recursive wdc-blue`: the parent dataset itself is never
        # snapshotted by sanoid (only its children are, above), so its
        # snapshot history on backup-gold never lines up with source and
        # syncoid refuses to touch it ("Cowardly refusing to destroy your
        # existing target") - which fails the whole run even though the
        # actual data/okii children sync fine underneath it.
        # --delete-target-snapshots: without it, syncoid only ever adds
        # snapshots - it never removes ones sanoid already expired on the
        # source, so backup-gold silently accumulates stale history forever
        # (confirmed: 319 vs 68 snapshots on data, 175 vs 31 on okii) and
        # eats into free space that never actually gets reclaimed.
        syncoid --delete-target-snapshots ${wdc-data-dataset} ${backup-gold-pool}/data
        syncoid --delete-target-snapshots ${wdc-okii-dataset} ${backup-gold-pool}/okii
      '';
    };

    systemd.timers.backup-gold-sync = lib.mkIf cfg.wdc1tb {
      description = "Try a backup-gold sync once daily, sometime between 4am-9am while away from the PC";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 04:00:00";
        Persistent = true;
        RandomizedDelaySec = "5h";
      };
    };

    custom.shell.packages = {
      zfs-destroy-dataset-snapshots = pkgs.writeShellApplication {
        name = "zfs-destroy-dataset-snapshots";
        runtimeInputs = [ pkgs.fzf ];
        text = ''
          if [ "$#" -ne 1 ]; then
            echo "usage: zfs-destroy-dataset-snapshots <dataset>" >&2
            exit 1
          fi
          dataset="$1"

          mapfile -t snapshots < <(zfs list -t snapshot "$dataset" -H -o name | grep autosnap)
          if [ "''${#snapshots[@]}" -eq 0 ]; then
            echo "No autosnap snapshots found for $dataset."
            exit 0
          fi

          mapfile -t selected < <(printf '%s\n' "''${snapshots[@]}" | fzf --multi \
            --header="TAB: toggle one | Ctrl-A: select all | Ctrl-D: deselect all | Enter: confirm" \
            --bind="ctrl-a:select-all" \
            --bind="ctrl-d:deselect-all")
          if [ "''${#selected[@]}" -eq 0 ]; then
            echo "Nothing selected, cancelled."
            exit 0
          fi

          echo "WILL DESTROY:"
          printf '  %s\n' "''${selected[@]}"

          read -r -p "Are you sure you want to destroy these snapshots? (y/n): " confirm
          if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
            for i in "''${selected[@]}"; do
              sudo zfs destroy "$i"
            done
          else
            echo "Operation cancelled."
          fi
        '';
      };
    };

    # add bookmarks for gtk
    hm = { ... }@hmCfg: {
      gtk.gtk3.bookmarks = lib.optionals cfg.wdc1tb [
        "file://${wdc-data-mountpoint}/ wdc-blue/data"
        "file://${wdc-okii-mountpoint}/ wdc-blue/okii"
        "file://${wdc-data-mountpoint}/_DOCUMENTS/ _DOCUMENTS"
        "file://${home-dir}/_CURRENT/ _CURRENT"
        "file://${wdc-data-mountpoint}/_SMALL/ _SMALL"
        "file://${wdc-data-mountpoint}/_MAIN/ _MAIN"
        "file://${wdc-data-mountpoint}/_SMALL/ _SMALL"
        "file://${wdc-data-mountpoint}/_MAIN/_NT_STUDIO/ _NT_STUDIO"
        "file://${wdc-data-mountpoint}/_MAIN/REAPER REAPER"

        "file://${wdc-okii-mountpoint}/_ANIME/ _ANIME"
        "file://${wdc-okii-mountpoint}/_FILM/ _FILM"
        "file://${wdc-data-mountpoint}/_SMALL/_BOOK/ _BOOK"
        "file://${wdc-data-mountpoint}/_SMALL/_IMAGE/ _IMAGE"
        "file://${wdc-data-mountpoint}/_SMALL/_MUSIC/ _MUSIC"
        "file://${wdc-data-mountpoint}/_SMALL/_GAME/ _GAME"
        "file://${wdc-data-mountpoint}/_SMALL/_H/ _H"
        "file://${wdc-data-mountpoint}/_FARMTASKER/ _FARMTASKER"
        "file://${wdc-data-mountpoint}/_DOCUMENTS/papers/ papers"
      ];
      # create symlinks for locations with ~
      home.file =
        let mkOutOfStoreSymlink = hmCfg.config.lib.file.mkOutOfStoreSymlink;
        in {
          "_MAIN".source = lib.mkIf cfg.wdc1tb
            (mkOutOfStoreSymlink "${wdc-data-mountpoint}/_MAIN");
          "Downloads".source = lib.mkIf cfg.wdc1tb
            (mkOutOfStoreSymlink "${wdc-data-mountpoint}/_DOWNLOADS");
          "Pictures".source = lib.mkIf cfg.wdc1tb
            (mkOutOfStoreSymlink "${wdc-data-mountpoint}/_PICTURES");
          "Videos".source = lib.mkIf cfg.wdc1tb
            (mkOutOfStoreSymlink "${wdc-data-mountpoint}/_VIDEOS");
          "Documents".source = lib.mkIf cfg.wdc1tb
            (mkOutOfStoreSymlink "${wdc-data-mountpoint}/_DOCUMENTS");
          # "Desktop".source = lib.mkIf cfg.wdc1tb
          #   (mkOutOfStoreSymlink "${wdc-data-mountpoint}/_DESKTOP");
          ".config/DecentSampler".source = lib.mkIf config.hm.custom.reaper.enable
            (mkOutOfStoreSymlink "${wdc-okii-mountpoint}/DecentSampler");
        };
    };
 
    # custom.persist = { home.directories = [ "Downloads" "Documents" "Videos" "Desktop" ]; };

    # symlinks from hdds
    # dest src
    systemd.tmpfiles.rules = lib.optionals cfg.enable [
      # "L+ ${wdc-data-mountpoint}/Wallpapers            - - - - /home/${user}/Pictures/Wallpapers"
      # "L+ ${wdc-data-mountpoint}/pr/rustpr             - - - - /home/${user}/pr/rustpr/ln/"
      # "L+ /home/${user}/_MAIN                          - - - - ${wdc-data-mountpoint}/_MAIN"
      # "L+ /home/${user}/_SMALL                         - - - - ${wdc-data-mountpoint}/_SMALL"
      # "L+ /home/${user}/_FARMTASKER                    - - - - ${wdc-data-mountpoint}/_FARMTASKER"
      # "L+ /home/${user}/_SMALL/_MUSIC                  - - - - ${wdc-data-mountpoint}/_MUSIC"
      # "L+ /home/${user}/_SMALL/_FILM                   - - - - ${wdc-data-mountpoint}/_FILM"
      # "L+ /home/${user}/_SMALL/_ANIME                  - - - - ${wdc-data-mountpoint}/_ANIME"
      # "L+ /home/${user}/tn                  - - - - ${wdc-data-mountpoint}/_ONLINE_TANK"
    ];

    # dual boot windows
    # use `lsblk -f` to find correct windows boot partition uuid
    boot.loader.grub = {
      extraEntries = lib.concatStringsSep "\n" (
        lib.optional cfg.windows ''
          menuentry "Windows 10" {
            insmod part_gpt
            insmod ntfs
            insmod search_fs_uuid
            insmod chain
            search --fs-uuid --set=root 8CCE-C9D5
            chainloader /EFI/Microsoft/Boot/bootmgfw.efi
          }
        ''
      );
    };


    fileSystems = lib.mkIf cfg.enable {
      # "/md/windows" = lib.mkIf cfg.windows {
      #   device = "/dev/disk/by-label/WINDOWS";
      #   fsType = "ntfs";
      #   neededForBoot = false;
      # };
      "/md/wdc-data" = lib.mkIf cfg.wdc1tb {
        device = "wdc-blue/data";
        fsType = "zfs";
        neededForBoot = false;
      };
      "/md/wdc-okii" = lib.mkIf cfg.wdc1tb {
        device = "wdc-blue/okii";
        fsType = "zfs";
        neededForBoot = false;
      };
    };
  };
}
