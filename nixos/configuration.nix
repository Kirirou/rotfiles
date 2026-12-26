{
  host,
  pkgs,
  config,
  user,
  ...
}:
{
  # Bootloader.
  boot.loader.systemd-boot.enable = false;
  boot.loader = {
    efi = {
      canTouchEfiVariables = true;
      efiSysMountPoint = "/boot";
    };
    grub = {
      memtest86.enable = true;

      enable = true;
      devices = [ "nodev" ];
      zfsSupport = true;
      efiSupport = true;
      # os-prober re-scans every attached disk (mounting each partition in
      # turn, including the slower spinning HDDs in wdc-blue) on every
      # single rebuild, just to rediscover the one dual-boot entry below -
      # which lives on a fixed partition/UUID that doesn't change. A static
      # extraEntries chainload gets the same result instantly instead of
      # paying that scan cost on every `nsw`.
      useOSProber = false;
      enableCryptodisk = true;
      default = "saved";
      theme = pkgs.custom.distro-grub-themes-nixos;
      gfxmodeBios = "1920x1080";
      gfxmodeEfi = "1920x1080";
      extraEntries = ''
        menuentry "Windows Boot Manager" {
          insmod part_gpt
          insmod fat
          insmod chain
          search --fs-uuid --set=root 6C91-D8E6
          chainloader /EFI/Microsoft/Boot/bootmgfw.efi
        }
      '';
    };
  };

  # ata3.00 (the KISSIN SATA SSD half of the zroot mirror, see
  # hardware.sane comment style below for the full story) throws
  # "failed command: FLUSH CACHE EXT ... error: { ABRT }" every hour on
  # the hour in sync with sanoid's hourly ZFS snapshots - confirmed via
  # journalctl across multiple boots to be isolated to this one drive
  # (the NVMe half of the same mirror never shows it). Usually the ATA
  # error-handler recovers in under a second, but when it lands during
  # heavy sustained I/O (eg. a `nh os switch` rebuild) it can stall the
  # whole zroot mirror's transaction-group commit and hard-freeze the
  # system (root cause of repeated unattended-rebuild freezes, not a
  # kernel bug - confirmed by the freeze recurring after a kernel
  # upgrade already ruled that out). This is a textbook NCQ-firmware
  # mismatch on a cheap SSD; disabling NCQ for just this one port/device
  # is the standard targeted fix, with no ZFS write-barrier trade-off
  # (unlike zfs_nocacheflush) and no need to touch the RT kernel.
  boot.kernelParams = [ "libata.force=3.00:noncq" ];

  # The HHKB Studio (PFU Limited, 04fe:0015) exposes its pointing-stick/dial
  # as a "System Control" HID usage that udev's input_id heuristic tags as
  # ID_INPUT_JOYSTICK=1 (confirmed via `udevadm info` on its event node), so
  # games/Proton see it as a bogus extra joystick even though it's only ever
  # used as an auxiliary mouse. Strip the tag for this device specifically.
  services.udev.extraRules = ''
    ACTION=="add|change", SUBSYSTEM=="input", ATTRS{idVendor}=="04fe", ATTRS{idProduct}=="0015", ENV{ID_INPUT_JOYSTICK}=""
  '';

  environment.systemPackages = [ pkgs.sbctl ]; # for secure boot
  # environment.variables = {
  #   CMAKE_POLICY_VERSION_MINIMUM = "3.5";
  # };

  fonts.packages = config.hm.custom.fonts.packages;

  powerManagement = {
    enable = true;
    cpuFreqGovernor = "performance";
  };

  systemd.enableEmergencyMode = false;

  networking.hostName = "${host}";

  networking.hosts = {
    "127.0.0.1" = [ "local.farmtasker.au" "116.250.178.114" ];
    "localhost" = [ "local.farmtasker.au" "116.250.178.114" "127.0.0.1" ];
    "desktop" = [ "local.farmtasker.au" "116.250.178.114" ];
    "omen" = ["192.168.1.104" "192.168.1.105" "192.168.12.22"];
    "192.168.12.22" = ["omen"];
    "192.168.1.104" = ["omen"];
    "192.168.1.105" = ["omen"];
  };

  # Enable networking
  networking.networkmanager.enable = true;

  # No default IPv6 route exists on this network (confirmed: `ip -6 route`
  # is empty), but glibc's getaddrinfo still returns/prefers AAAA records
  # for dual-stack hosts by default - anything that doesn't do a full
  # Happy-Eyeballs-style fallback (eg. ollama's registry pulls) ends up
  # trying the dead IPv6 path first and fails outright instead of just
  # using the IPv4 address that actually works. Standard RFC 3484 fix:
  # give IPv4-mapped addresses higher precedence than native IPv6.
  networking.getaddrinfo.precedence = {
    "::ffff:0:0/96" = 100;
  };

  # Set Your time zone.
  time.timeZone = "Australia/Hobart";

  # Locale Extra
  i18n = {
    defaultLocale = "en_US.UTF-8";
    extraLocaleSettings = {
      LC_ADDRESS = "en_AU.UTF-8";
      LC_IDENTIFICATION = "en_AU.UTF-8";
      LC_MEASUREMENT = "en_AU.UTF-8";
      LC_MONETARY = "en_AU.UTF-8";
      LC_NAME = "en_AU.UTF-8";
      LC_NUMERIC = "en_AU.UTF-8";
      LC_PAPER = "en_AU.UTF-8";
      LC_TELEPHONE = "en_AU.UTF-8";
      # Still can't remember the names of the months in Ukranian, for fuck's sake
      LC_TIME = "uk_UA.UTF-8";
    };
  };

  # Configure X11
  services.xserver = {
    # bye bye xterm
    excludePackages = [ pkgs.xterm ];
  };

  hardware.sane = {
    enable = true;
    # epson-escpr/epson-escpr2 are ESC/P-R *print* drivers (confirmed via
    # their meta.description: "Driver (generic driver)") - they were never
    # real SANE backends, just latently tolerated here until a newer
    # nixpkgs added an assertion requiring every hardware.sane.extraBackends
    # package to set passthru.saneBackendNames, which broke the build.
    # epsonscan2 (an actual "scanner driver") is the one that provides
    # scanning; printing already gets epson-escpr/epson-escpr2 correctly via
    # services.printing.drivers below.
    extraBackends = [
      pkgs.sane-airscan
      pkgs.epsonscan2
      # pkgs.epkowa
    ];
  };
  services.printing = {
    enable = true;
    drivers = [
      pkgs.epson-escpr2
      pkgs.epson-escpr
      pkgs.epsonscan2
      pkgs.cups-pdf-to-pdf
      pkgs.gutenprint
      # pkgs.epkowa
      pkgs.sane-airscan
      pkgs.simple-scan
    ];
  };
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    openFirewall = true;
  };

  systemd.settings = {
    Manager = {
      DefaultLimitNOFILE = "524288";
      DefaultTimeoutStopSec = "10s";
    };
  };
  security.pam.loginLimits = [
    {
      domain = "*";
      type = "soft";
      item = "nofile";
      value = "524288";
    }
    {
      domain = "*";
      type = "hard";
      item = "nofile";
      value = "524288";
    }
  ];


  # Reboot/poweroff for unprivileged users
  # Grants permissions to reboot/poweroff machine to users in the users group.
  security = {
    sudo.enable = true;
    # i can't type xD
    sudo.extraConfig = "Defaults passwd_tries=10";

    # Let `nh os switch/boot` (nsw/nsb) run unattended overnight without a
    # password prompt stalling an unattended rebuild+shutdown. `nh` doesn't
    # shell out to the nixos-rebuild script - confirmed via `strings
    # $(which nh)` - it elevates by calling `sudo nix-env --profile
    # /nix/var/nix/profiles/system --set <path>` directly, then wraps
    # switch-to-configuration in `sudo systemd-run ... <store path>/bin/
    # switch-to-configuration switch|boot`, so those are the exact three
    # binaries that need to run without a password; nothing else does.
    # Also runs a `sudo true` probe first to validate elevation before the
    # real privileged steps - confirmed live via `journalctl -t sudo`
    # showing `COMMAND=/run/current-system/sw/bin/true` get rejected ("a
    # password is required") on the first unattended nsb attempt, which
    # aborted the whole run before it ever reached the three commands above.
    # (The final `systemctl poweroff` needs no sudo rule at all - polkit
    # already authorizes an active local session for that by default,
    # confirmed via `pkcheck --action-id org.freedesktop.login1.power-off`.)
    sudo.extraRules = [
      {
        users = [ user ];
        commands = [
          { command = "/run/current-system/sw/bin/true"; options = [ "NOPASSWD" ]; }
          { command = "/run/current-system/sw/bin/nix-env"; options = [ "NOPASSWD" ]; }
          { command = "/run/current-system/sw/bin/systemd-run"; options = [ "NOPASSWD" ]; }
          { command = "/nix/store/*/bin/switch-to-configuration"; options = [ "NOPASSWD" ]; }
        ];
      }
    ];
  };

  # enable sysrq in case of a hung/wedged system (eg. a GPU driver flip
  # hang that wedges the compositor's event loop but leaves the kernel
  # itself responsive) - these are handled directly by the kernel's raw
  # keyboard driver, bypassing a stuck compositor the same way the power
  # button's ACPI event does, letting you dump diagnostic state (Alt+SysRq+T
  # for every task's backtrace, +W for just the blocked ones) or do a safe
  # sync+remount-ro+reboot (the "REISUB" sequence) instead of a true power
  # cut, which risks filesystem/ZFS corruption a clean sysrq reboot avoids.
  boot.kernel.sysctl."kernel.sysrq" = 1;

  # enable opengl
  hardware.graphics = {
    enable = true;
  };

  # zram
  zramSwap.enable = true;

  # do not change this value
  system.stateVersion = "23.05";
}
