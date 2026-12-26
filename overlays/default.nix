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

      # Upstream nixpkgs bug: devenv (pulled in by home-manager's shell
      # packages) vendors its own pinned Nix fork via nixVersions.nixComponents_git
      # (see pkgs/by-name/de/devenv/package.nix), but whatever libgit2 that
      # scope actually resolves to at build time is 2.0.0 - a major version
      # ahead of nixpkgs' own libgit2 (1.9.7) - while the vendored fork's
      # git-utils.cc still calls the pre-2.0 API (GIT_STATUS_OPT_*,
      # git_status_foreach_ext, etc), so it fails to compile. Pinning this
      # scope's libgit2 explicitly to nixpkgs' own 1.9.7 (which the source
      # does compile against - confirmed by nixComponents_2_35 building fine
      # elsewhere) sidesteps it regardless of why 2.0.0 was being pulled in.
      nixVersions = prev.nixVersions // {
        nixComponents_git = prev.nixVersions.nixComponents_git.overrideScope (
          _: _: {
            libgit2 = prev.libgit2;
          }
        );
      };

      # Upstream nixpkgs bug: proton-vpn's installed dist-info metadata name
      # doesn't match the derivation's pname, which trips nixpkgs' python
      # metadata-consistency check ("No package metadata was found for
      # proton-vpn") and fails the build outright. dontCheckPythonMetadata
      # is the hook's own documented escape hatch for exactly this mismatch
      # (pkgs/development/interpreters/python/hooks/python-metadata-check-hook.sh) -
      # skips the check, doesn't change anything about the built package.
      proton-vpn = prev.proton-vpn.overrideAttrs (_: {
        dontCheckPythonMetadata = true;
      });

      # Upstream nixpkgs bug: python3.14.11's own Sphinx docs build is
      # broken (FileNotFoundError: tools/static/search_scorer.js - missing
      # from the release tarball but still referenced by Doc/conf.py).
      # python3.doc is a separate passthru derivation, not an output of
      # python3 itself, so it needs overriding directly rather than via
      # python3.overrideAttrs. Something in the system closure (not yet
      # pinned down to one specific package) ends up requiring python3.doc
      # just by having python3 installed anywhere in it - this stub keeps
      # that from failing the whole build over docs nothing here reads.
      python3 = prev.python3 // {
        doc = prev.runCommand "python3.14-3.14.11-doc" { } "mkdir -p $out";
      };

      opensubdiv = (prev.opensubdiv.override {
        cudaSupport = true;
      }).overrideAttrs (o: {
        # CUDA builds hit a known CMake+NVCC race: the osd_static_gpu and
        # osd_dynamic_gpu targets both generate a CUDA dependency-scan temp
        # file (*.depend.tmp) under make -jN, and one target's cleanup can
        # delete it out from under the other before its rename completes -
        # "Error copying file ... .depend.tmp ... No such file or
        # directory", killing the whole build nondeterministically.
        # Building this one derivation serially avoids the race entirely
        # (confirmed class of bug upstream, not specific to this overlay).
        enableParallelBuilding = false;
      });
      blender = prev.blender.override {
        cudaSupport = true;
      };

      # Upstream nixpkgs bug: turbo-unwrapped 2.11.14 (a build dependency
      # of modrinth-app, see home-manager/programs/minecraft-launchers.nix)
      # still uses the `box` pattern syntax (unstable box_patterns feature)
      # to match through a Box in two arms of turborepo-cache's
      # multiplexer.rs. That feature has since been fully removed from the
      # nightly rustc this nixpkgs revision uses (RUSTC_BOOTSTRAP=1), so it
      # no longer compiles at all. ./turbo-box-patterns.patch rewrites each
      # arm to bind the Box by ref and check its contents with a matches!
      # guard instead - semantically identical (just inspecting the boxed
      # error's variant), and compiles on any rustc, so no need to pin an
      # older toolchain just for this.
      turbo-unwrapped = prev.turbo-unwrapped.overrideAttrs (o: {
        patches = (o.patches or []) ++ [./turbo-box-patterns.patch];
      });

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

      # Upstream zathura has no animated scrolling: every scroll shortcut
      # (half-page, full-page, j/k-style step scrolls) snaps the view to
      # its new position in one frame - jarring compared to viewers that
      # ease into it. zathura-smooth-scroll.patch adds a short eased
      # animation (position_set_animated(), see zathura.c/zathura.h) and
      # points the scroll shortcuts at it, leaving actual jumps (TOP/BOTTOM,
      # search, synctex, reload) instant since those are "go to a place"
      # actions, not incremental scrolls.
      zathuraPkgs = prev.zathuraPkgs.overrideScope (
        _: prevScope: {
          zathura_core = prevScope.zathura_core.overrideAttrs (o: {
            patches = (o.patches or []) ++ [./zathura-smooth-scroll.patch];
          });
        }
      );

    })
    inputs.nix-minecraft.overlay
  ];
}
