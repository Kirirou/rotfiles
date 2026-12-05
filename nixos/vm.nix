{
  config,
  lib,
  user,
  pkgs,
  ...
}: let
  cfg = config.custom.vm;
in {
  config = lib.mkIf cfg.enable {
    programs.virt-manager.enable = true;

    users.groups.libvirtd.members = ["${user}"];
    users.users.${user}.extraGroups = [ "libvirtd" "kvm" ];

    virtualisation.libvirtd.enable = true;
    # Windows VM boots its real/dual-boot NTFS partition (raw disk
    # passthrough, not a fresh virtual disk) - emulated TPM lets BitLocker
    # (if it was ever enabled on bare metal) keep working, and costs
    # nothing if it wasn't.
    virtualisation.libvirtd.qemu.swtpm.enable = true;

    virtualisation.spiceUSBRedirection.enable = true;

    # libvirt-12.8.0 ships its own virt-secret-init-encryption.service
    # (encrypts a random key into /var/lib/libvirt/secrets/, which
    # libvirtd.service then decrypts via LoadCredentialEncrypted=) with only
    # `Before=libvirtd.service` - no `After=libvirtd-config.service`, which
    # is the unit whose StateDirectory actually creates
    # /var/lib/libvirt/secrets/. First activation hit the race: the
    # encryption step ran before that directory existed, wrote nothing, and
    # libvirtd.service then failed trying to decrypt a key that was never
    # written (the TPM TCTI error in the log is just systemd-creds' generic
    # probe noise - confirmed via /dev/tpm*/sys/class/tpm both empty, no
    # TPM hardware is actually involved). Force the ordering explicitly.
    systemd.services.virt-secret-init-encryption = {
      after = [ "libvirtd-config.service" ];
      requires = [ "libvirtd-config.service" ];
      # Confirmed the ordering fix above shipped correctly and the *same*
      # TPM error still happened - so this isn't the StateDirectory race,
      # it's systemd-creds' default --with-key=auto picking tpm2 sealing
      # (likely some ACPI/firmware TPM2 indicator on this board) for a
      # host that has no actual TPM device node (/dev/tpm*, /sys/class/tpm
      # both confirmed empty). libvirtd.service's LoadCredentialEncrypted=
      # then can't open /dev/tpmrm0 to unseal it. Force host-only key
      # wrapping instead - no TPM involved at all, ever.
      serviceConfig.ExecStart = lib.mkForce (toString (pkgs.writeShellScript "virt-secret-init-encryption" ''
        ${lib.getExe' pkgs.coreutils "dd"} if=/dev/random status=none bs=32 count=1 | ${lib.getExe' pkgs.systemd "systemd-creds"} encrypt --with-key=host --name=secrets-encryption-key - /var/lib/libvirt/secrets/secrets-encryption-key
      ''));
    };

    # --- Intel iGPU passthrough for the Windows VM ---
    # Goal: RTX 3060 Ti stays Linux's one and only GPU, always, at full
    # 5120x1440@144 - zero changes to Hyprland, ever. The iGPU (currently
    # disabled in BIOS, which is also why virtualisation/VT-d is off right
    # now - see hosts/desktop/default.nix) gets dedicated entirely to the
    # VM instead, for casual Windows use. This is full dedication, not
    # Intel GVT-g mediated sharing (the i915.enable_gvt/force_probe params
    # that used to live in nixos/nvidia.nix were leftover from an old,
    # currently-disabled Waydroid setup and were removed as unrelated).
    #
    # Needs, in order:
    #   1. BIOS: enable VT-x/VT-d *and* the iGPU/multi-monitor option.
    #      Reboot.
    #   2. After that reboot, the iGPU will show in `lspci -nn`. Take its
    #      PCI ID (and its HD Audio function's ID, if it has one - Intel
    #      iGPUs often don't ship a separate audio function the way
    #      discrete GPUs do, but check) and fill in vfioIds below.
    #   3. nsw, reboot once more. From that point on the iGPU is
    #      vfio-pci-bound from early boot every time - no further reboots
    #      needed to start/stop the VM.
    boot = {
      # PCI ID confirmed live: 00:02.0 Display controller [0380]: Intel
      # Corporation CoffeeLake-S GT2 [UHD Graphics 630] [8086:3e92]. No
      # separate HD Audio function for it (unlike the NVIDIA card's
      # 01:00.0/01:00.1 pair) - this platform's audio lives on the PCH,
      # not tied to the iGPU's own PCI slot.
      kernelParams = [ "intel_iommu=on" "iommu=pt" "vfio-pci.ids=8086:3e92" ];
      initrd.kernelModules = [ "vfio_pci" "vfio" "vfio_iommu_type1" ];
    };

    custom.persist = {
      root.directories = ["/var/lib/libvirt"];
      root.cache = [
        "/home/${user}/.cache/libvirt"
        "/home/${user}/.cache/virt-manager"
      ];
    };
  };
}

