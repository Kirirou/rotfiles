{
  pkgs,
  config,
  lib,
  user,
  ...
}:
{
  imports = [
    # hardware
    ./hdds.nix
    ./nvidia.nix
    ./zfs.nix
    ./audio.nix
    ./keyd.nix
    ./sensors.nix
    ./vm.nix
    ./oomd.nix

    ./auth.nix
    ./samba.nix
    ./fileshare.nix
    ./monero.nix
    ./xmrig.nix
    # ./sws.nix # need for later
    ./dns.nix
    ./pr_managment.nix
    ./nginx.nix
    ./configuration.nix
    ./wine.nix
    ./docker.nix
    ./llm.nix
    ./jellyfin.nix
    ./filezilla.nix
    ./flatpak.nix
    ./hyprland.nix
    ./mango.nix
    ./impermanence.nix
    ./nix.nix
    ./plasma.nix
    ./sops.nix
    ./gh.nix
    ./transmission.nix
    ./users.nix
    ./surrealdb.nix
    ./minecraft
    ./steam.nix
    ./lutris.nix
    ./sleep.nix
    ./input.nix
    ./bluetooth.nix
    ./hotspot.nix
    ./vpn.nix
  ];

  config = {
    # automount disks
    services.gvfs.enable = true;
    # services.devmon.enable = true;
    programs.dconf.enable = true;

    # Disabled: zero traffic in/out across a full day+ of uptime, redundant
    # with wayvnc for remote access.
    services.teamviewer.enable = false;

    environment = {
      etc = {
        # universal git settings
        "gitconfig".text = config.hm.xdg.configFile."git/config".text;
        # get gparted to use system theme
        "xdg/gtk-3.0/settings.ini".text = config.hm.xdg.configFile."gtk-3.0/settings.ini".text;
      };

      # install fish completions for fish
      # https://github.com/nix-community/home-manager/pull/2408
      pathsToLink = [ "/share/fish" ];

      variables = {
        TERMINAL = lib.getExe config.hm.custom.terminal.package;
        EDITOR = config.hm.custom.shell.defaultEditor;
        VISUAL = config.hm.custom.shell.defaultEditor;
        MANPAGER = config.hm.custom.shell.defaultEditor;
        NIXPKGS_ALLOW_UNFREE = "1";
        STARSHIP_CONFIG = "${config.hm.xdg.configHome}/starship.toml";
      };

      # use some shell aliases from home manager
      shellAliases = {
        inherit (config.hm.programs.bash.shellAliases)
          eza
          ls
          ll
          la
          lla
          ;
      }
      // {
        inherit (config.hm.home.shellAliases)
          # eza related

          t
          tree
          y # yazi
          ;
      };

      systemPackages =
        with pkgs;
        [
          vim
          iptables
          stdmanpages
          curl
          eza
          killall
          ntfs3g
          procps
          ripgrep
          htop
          iotop
          procs
          glib
          # jmtpfs
          # mtpfs
          iftop
          # ventoy
          stress
          stress-ng
          dmidecode
          memtester
          wget
          dig
          lsof
          nmap
          arp-scan
          wireshark
          dhcpcd
          netdiscover
          aria2
          speedtest-cli
          axel
          inetutils
          usbutils
          zellij
          efibootmgr
          powertop
          powerstat
          brightnessctl
          ddcutil
          smartmontools
          nvme-cli
          parted
          ddcutil
          sysstat
          scrcpy
          # cmake
          # Plain python3, not .withPackages - nothing here currently
          # requests any extra packages (xdis below is commented out), and
          # .withPackages's buildEnv wrapper hardcodes pkgs.python3.doc into
          # its merged output regardless of what's requested - which is
          # presently a broken build (upstream CPython 3.14.11's Sphinx doc
          # build fails: FileNotFoundError on tools/static/search_scorer.js,
          # not something in our control). Revert to .withPackages (ps: with
          # ps; [ xdis ]) if/when an actual extra package is needed again.
          python3

          glib
          gtk3
          nss
          nspr
          atk
          at-spi2-atk
          at-spi2-core
          mesa
          libdrm
          cups
          libxkbcommon
          alsa-lib
          pulseaudio
          libx11
          libxcomposite
          libxdamage
          libxfixes
          libxrandr
          libxcursor
          libxi
          libxtst

          gdb
          scanmem

          wayvnc

          jdk25

          android-tools
          poppler-utils
          cups-pdf-to-pdf
          sane-airscan
          simple-scan
          # xsane
        ]
        ++
          # install gtk theme for root, some apps like gparted only run as root
          (with config.hm.gtk; [
            theme.package
            iconTheme.package
          ])
        # add custom user created shell packages
        ++ (lib.attrValues config.custom.shell.finalPackages)
        ++ (lib.optional config.hm.custom.helix.enable helix)
        ++ (lib.optional config.hm.custom.discord.enable vesktop);
    };

    # add custom user created shell packages to pkgs.custom.shell
    nixpkgs.overlays = [
      (_: prev: {
        custom = prev.custom // {
          shell = config.custom.shell.finalPackages // config.hm.custom.shell.finalPackages;
        };
      })
    ];

    # setup fonts
    fonts.packages = config.hm.custom.fonts.packages ++ [ pkgs.custom.rofi-themes ];

    programs = {
      # use same config as home-manager
      bash = {
        interactiveShellInit = config.hm.programs.bash.initExtra;
        loginShellInit = config.hm.programs.bash.profileExtra;
      };

      # bye bye nano
      nano.enable = lib.mkForce false;
    };

    # faster boot times
    # systemd.services.NetworkManager-wait-online.enable = false;

    systemd.services."user@".serviceConfig.Delegate = "cpu cpuset io memory pids";

    # use gtk theme on qt apps
    qt = {
      enable = true;
      platformTheme = null; # was "gnome", but disabling due to qgnomeplatform not building
      style = "adwaita-dark";
    };

    # fix opening terminal for nemo / thunar by using xdg-terminal-exec spec
    xdg.terminal-exec = {
      enable = true;
      settings = {
        default = [ "${config.hm.custom.terminal.package.pname}.desktop" ];
      };
    };

    custom.persist = {
      root.directories = lib.mkIf config.hm.custom.wifi.enable [ "/etc/NetworkManager" ];

      home.directories = [ ".local/state/wireplumber" "Applications" ];
    };
  };
}
