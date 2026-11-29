{
  inputs,
  lib,
  pkgs,
  ...
}: let
  # include generated sources from nvfetcher
  sources = import ./generated.nix {
    inherit
      (pkgs)
      fetchFromGitHub
      fetchurl
      fetchgit
      dockerTools
      ;
  };
in {
  nixpkgs.overlays = [
    (_: prev: {
      # include custom packages
      custom =
        (prev.custom or {})
        // {
          lib = pkgs.callPackage ./lib.nix {inherit (prev) pkgs;};
        }
        // (import ../packages {
          inherit (prev) pkgs;
          inherit inputs;
        });

      # cudaPackages = prev.cudaPackages_12_6;
      # cudaPackages_merged = prev.cudaPackages_12_6;
      # cudaPackages_merged = throw "TRACE: referenced pkgs.cudaPackages_merged";
      # cudaPackages = prev.cudaPackages // {
      #   # optional, in case something grabs a specific attr
      #   cuda_cuobjdump = throw "TRACE: referenced pkgs.cudaPackages.cuda_cuobjdump";
      # };

      obs-studio-plugins = prev.obs-studio-plugins // {
        # fix const qualifier compilation error
        obs-advanced-masks =
          prev.obs-studio-plugins.obs-advanced-masks.overrideAttrs (o: {
            postPatch = (o.postPatch or "") + ''
              substituteInPlace src/obs-utils.c \
                --replace-fail \
                  "char *pos = strrchr(file_name, '/');" \
                  "const char *pos = strrchr(file_name, '/');"
            '';
          });

        # allow deprecated OBS API declarations
        obs-dvd-screensaver =
          prev.obs-studio-plugins.obs-dvd-screensaver.overrideAttrs (o: {
            NIX_CFLAGS_COMPILE =
              (o.NIX_CFLAGS_COMPILE or "")
              + " -Wno-error=deprecated-declarations";
          });

        # fix const qualifier compilation error
        obs-stroke-glow-shadow =
          prev.obs-studio-plugins.obs-stroke-glow-shadow.overrideAttrs (o: {
            postPatch = (o.postPatch or "") + ''
              substituteInPlace src/obs-utils.c \
                --replace-fail \
                  "char *pos = strrchr(file_name, '/');" \
                  "const char *pos = strrchr(file_name, '/');"
            '';
          });
      };

      # fix CUDA 13 incompatibility in XMRig
      xmrig-cuda = (prev.xmrig-cuda.override {
          cudaPackages = prev.cudaPackages_12;
        }).overrideAttrs (o: {
          cmakeFlags = (o.cmakeFlags or []) ++ [
            "-DCUDA_ARCH=86"
          ];
      });

      # fix SurrealDB build dependencies
      surrealdb = prev.surrealdb.overrideAttrs (o: {
        buildInputs = (o.buildInputs or []) ++ [
          prev.zstd
        ];

        preBuild = (o.preBuild or "") + ''
          unset JEMALLOC_OVERRIDE
          unset X86_64_UNKNOWN_LINUX_GNU_JEMALLOC_OVERRIDE
        '';
      });

      opensubdiv = prev.opensubdiv.override {
        cudaSupport = true;
      };
      blender = prev.blender.override {
        cudaSupport = true;
      };

      # cmake = prev.cmake.overrideAttrs (oldAttrs: {
      #   cmakeFlags = oldAttrs.cmakeFlags or [] ++ [
      #     "-DCMAKE_POLICY_VERSION_MINIMUM=3.5"
      #   ];
      # });
      
      hyprlock = prev.hyprlock.overrideAttrs (_: sources.hyprlock);

      # Pinned nixpkgs' yt-dlp (2026.10.26) hits a real upstream bug: the
      # bundled EJS player-JS challenge solver throws "a.addOnDisposeCallback
      # is not a function" for current YouTube players (05a4ffc0, b485e332,
      # etc), so every download fails with "Requested format is not
      # available" - confirmed via https://github.com/yt-dlp/yt-dlp/issues/18123,
      # not deno-specific (node hits the same TypeError), and fixed upstream
      # in 2026.11.23 by switching the default player_js_variant to "tv".
      yt-dlp = prev.yt-dlp.overrideAttrs (o: {
        version = "2026.11.23";
        src = prev.fetchFromGitHub {
          owner = "yt-dlp";
          repo = "yt-dlp";
          tag = "2026.11.23";
          hash = "sha256-BpxnzY9GOs9sTv/ZWAwYiiJS7VfaMtp5HHOtXDAGgc0=";
        };
      });

      # add default font to silence null font errors
      lsix = prev.lsix.overrideAttrs (o: {
        postFixup = ''
          substituteInPlace $out/bin/lsix \
            --replace '#fontfamily=Mincho' 'fontfamily="JetBrainsMono-NF-Regular"'
          ${o.postFixup}
        '';
      });

      # nixos-small logo looks like ass
      neofetch = prev.neofetch.overrideAttrs (o: {
        patches = (o.patches or []) ++ [./neofetch-nixos-small.patch];
      });

      # fix nix package count for nitch
      nitch = prev.nitch.overrideAttrs (o: {
        patches = (o.patches or []) ++ [./nitch-nix-pkgs-count.patch];
      });

    })
    inputs.nix-minecraft.overlay
  ];
}
