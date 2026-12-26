{
  config,
  host,
  lib,
  pkgs,
  ...
}: let
  rots = "/persist${config.home.homeDirectory}/pr/rotfiles";
in {
  home = {
    packages = with pkgs; [
      nh
      nil
      nix-output-monitor
      nixfmt
      nvfetcher
    ];

    shellAliases = {
      nvfetcher-flat = "nvfetcher --build-dir .";
      nsh = "nix-shell --command fish -p";
      nix-update-input = "nix flake lock --update-input";
    };
  };

  custom.shell.packages = {
    # outputs the current nixos generation
    nix-current-generation = ''
      GENERATIONS=$(sudo nix-env --list-generations --profile /nix/var/nix/profiles/system | grep current | awk '{print $1}')
      # add generation number from before desktop format
      echo $(( GENERATIONS ))
    '';
    # build flake but don't switch
    nbuild = pkgs.writeShellApplication {
      name = "nbuild";
      runtimeInputs = with pkgs; [custom.shell.nsw];
      text = ''
        if [ "$#" -eq 0 ]; then
            nsw --dry --hostname "${host}"
        else
            # provide hostname as the first argument
            nsw --dry --hostname "$@"
        fi
      '';
    };
    # Migrate any newly-persisted path (custom.persist.*) that already has
    # real, live data into /persist before impermanence's own activation
    # script gets to it. That script refuses outright - "A file already
    # exists at ..." - whenever a real file/directory sits at the live
    # path but nothing yet exists at the matching /persist path, since it
    # won't guess whether to keep/merge/discard; this is the one case
    # where the right move is unambiguous (there's nothing at /persist
    # yet, so just move it there), so do that automatically instead of
    # hitting the same manual-mv-then-rerun dance every time a
    # pre-existing file/directory gets persisted for the first time.
    persist-migrate = pkgs.writeShellApplication {
      name = "persist-migrate";
      runtimeInputs = with pkgs; [ jq ];
      text = ''
        cd ${rots}

        migrate() {
          local live="$1" persisted="$2"
          [ -e "$persisted" ] && return 0   # already migrated
          [ -e "$live" ] || [ -L "$live" ] || return 0  # nothing to migrate
          [ -L "$live" ] && return 0        # already impermanence-linked
          echo "persist-migrate: $live -> $persisted"
          mkdir -p "$(dirname "$persisted")"
          mv "$live" "$persisted"
        }

        # No stderr redirect here on purpose - this used to be `2>/dev/null`,
        # which meant any real failure (eg. a new file not yet `git add`ed,
        # which flakes can't see at all) left $json empty and silently
        # aborted persist-migrate (and with it, the rest of nsw, which calls
        # this first) under set -e with zero visible error text - "nsw does
        # nothing" with no clue why. Letting the real nix error print is
        # strictly more useful than a silent no-op.
        json=$(nix eval --json ".#nixosConfigurations.${host}.config" --apply '
          c: {
            rootFiles = c.custom.persist.root.files;
            rootDirs = c.custom.persist.root.directories;
            rootCache = c.custom.persist.root.cache;
            homeFiles = c.custom.persist.home.files ++ c.hm.custom.persist.home.files;
            homeDirs = c.custom.persist.home.directories ++ c.hm.custom.persist.home.directories;
            homeCache = c.hm.custom.persist.home.cache;
          }
        ')

        while IFS= read -r p; do migrate "$p" "/persist$p"; done \
          < <(echo "$json" | jq -r '.rootFiles[], .rootDirs[]')
        while IFS= read -r p; do migrate "$p" "/persist/cache$p"; done \
          < <(echo "$json" | jq -r '.rootCache[]')
        while IFS= read -r p; do migrate "$HOME/$p" "/persist$HOME/$p"; done \
          < <(echo "$json" | jq -r '.homeFiles[], .homeDirs[]')
        while IFS= read -r p; do migrate "$HOME/$p" "/persist/cache$HOME/$p"; done \
          < <(echo "$json" | jq -r '.homeCache[]')

        cd - > /dev/null
      '';
    };
    # switch via nix flake
    nsw = pkgs.writeShellApplication {
      name = "nsw";
      runtimeInputs = with pkgs; [
        git
        nh
        ripgrep
        custom.shell.nix-current-generation
        custom.shell.persist-migrate
      ];
      text = ''
        sudo -l &>/dev/null
        cd ${rots}

        persist-migrate

        # stop bothering me about untracked files
        untracked_files=$(git ls-files --exclude-standard --others .)
        if [ -n "$untracked_files" ]; then
          while IFS= read -r file; do
            git add -- "$file"
          done <<< "$untracked_files"
        fi

        # separate nh arguments from Nix arguments
        nh_args=()
        nix_args=()
        forward_to_nix=false
        skip_next=false
        dry_run=false

        for arg in "$@"; do
          if [[ "$forward_to_nix" == true ]]; then
            nix_args+=("$arg")
          elif [[ "$skip_next" == true ]]; then
            skip_next=false
          else
            case "$arg" in
              --)
                forward_to_nix=true
                ;;
              --hostname)
                skip_next=true
                ;;
              --hostname=*)
                ;;
              --dry)
                dry_run=true
                nh_args+=("$arg")
                ;;
              *)
                nh_args+=("$arg")
                ;;
            esac
          fi
        done

        # force switch to always use current host
        nh os switch "''${nh_args[@]}" \
          --hostname ${host} ${rots} \
          -- --option eval-cache false "''${nix_args[@]}"

        # only relevant if --dry is not passed
        if [[ "$dry_run" == false ]]; then
          echo -e "Switched to Generation \033[1m$(nix-current-generation)\033[0m"
        fi
        cd - > /dev/null
      '';
    };    # build into boot via nix flake, without switching live
    nsb = pkgs.writeShellApplication {
      name = "nsb";
      runtimeInputs = with pkgs; [
        git
        nh
        ripgrep
        custom.shell.nix-current-generation
      ];
      text = ''
        sudo -l &>/dev/null
        cd ${rots}

        # stop bothering me about untracked files
        untracked_files=$(git ls-files --exclude-standard --others .)
        if [ -n "$untracked_files" ]; then
          while IFS= read -r file; do
          git add -- "$file"
          done <<< "$untracked_files"
        fi

        # force boot to always use current host
        if [[ "$*" == *"--hostname"* ]]; then
            cleaned_args=("''${@/--hostname [^[:space:]]*/--hostname ${host}}")
            nh os boot "''${cleaned_args[@]}" ${rots} -- --option eval-cache false
        else
            nh os boot "$@" --hostname ${host} ${rots} -- --option eval-cache false
        fi

        # only relevant if --dry is not passed
        if [[ "$*" != *"--dry"* ]]; then
          echo -e "Will boot into Generation \033[1m$(nix-current-generation)\033[0m next reboot"
        fi
        cd - > /dev/null
      '';
    };
    # test via nix flake
    nts = pkgs.writeShellApplication {
      name = "nts";
      runtimeInputs = with pkgs; [
        git
        nh
        ripgrep
        custom.shell.nix-current-generation
      ];
      text = ''
        cd ${rots}

        # stop bothering me about untracked files
        untracked_files=$(git ls-files --exclude-standard --others .)
        if [ -n "$untracked_files" ]; then
            while IFS= read -r file; do
                git add -- "$file"
            done <<< "$untracked_files"
        fi

        # force test to always use current host
        if [[ "$*" == *"--hostname"* ]]; then
            cleaned_args=("''${@/--hostname [^[:space:]]*/--hostname ${host}}")
            nh os test "''${cleaned_args[@]}" ${rots} -- --option eval-cache false
        else
            nh os test "$@" --hostname ${host} ${rots} -- --option eval-cache false
        fi

        # only relevant if --dry is not passed
        if [[ "$*" != *"--dry"* ]]; then
          echo -e "tested to Generation \033[1m$(nix-current-generation)\033[0m"
        fi
        cd - > /dev/null
      '';
    };

      nv-update = pkgs.writeShellApplication {
        name = "nv-update";
        runtimeInputs = with pkgs; [
          fd
          nvfetcher
        ];
        text = # sh
          ''
            pushd ${rots} > /dev/null

            if [ "$#" -eq 0 ]; then
              # run nvfetcher for overlays
              nvfetcher --keep-old --config overlays/nvfetcher.toml --build-dir overlays

              # run nvfetcher for packages
              mapfile -t pkg_tomls < <(fd nvfetcher.toml packages)

              for pkg_toml in "''${pkg_tomls[@]}"; do
                  pkg_dir=$(dirname "$pkg_toml")
                  nvfetcher --keep-old --config "$pkg_toml" --build-dir "$pkg_dir"
              done
            else
              # special case
              if [ "$1" = "main" ]; then
                nvfetcher --keep-old --config overlays/nvfetcher.toml --build-dir overlays
              elif  [[ -d "./packages/$1" ]]; then
                # run nvfetcher for just the package
                nvfetcher --keep-old --config "./packages/$1/nvfetcher.toml" --build-dir "./packages/$1"
              else
                # run nvfetcher for overlays
                nvfetcher --keep-old --config overlays/nvfetcher.toml --build-dir overlays
              fi
              exit
            fi
            popd > /dev/null
          '';
    };
    
    
    # update via nix flake
    upd8 = pkgs.writeShellApplication {
      name = "upd8";
      runtimeInputs = with pkgs; [
        nvfetcher
        custom.shell.nsw
        custom.shell.nv-update
      ];
      text = ''
        cd ${rots}
        nix flake update
        nv-update
        nsw "$@"
        cd - > /dev/null
      '';
    };
    # nix garbage collection
    ngc = ''
      # sudo rm /nix/var/nix/gcroots/auto/*
      if [ "$#" -eq 0 ]; then
        sudo nix-collect-garbage -d
      else
        sudo nix-collect-garbage "$@"
      fi
    '';
    # utility for creating a nix repl, allows editing within the repl.nix
    # https://bmcgee.ie/posts/2023/01/nix-and-its-slow-feedback-loop/
    nrepl = ''
      if [[ -f repl.nix ]]; then
        nix repl --arg host '"${host}"' --file ./repl.nix "$@"
      # use flake repl if not in a nix project
      elif [[ $(find . -maxdepth 1 -name "*.nix" | wc -l) -eq 0 ]]; then
        cd ${rots}
        nix repl --arg host '"${host}"' --file ./repl.nix "$@"
        cd - > /dev/null
      else
        nix repl "$@"
      fi
    '';
    # build local package if possible, otherwise build config
    nb = pkgs.writeShellApplication {
      name = "nb";
      runtimeInputs = with pkgs; [
        nom
        custom.shell.nbuild
      ];
      text = ''
        if [[ $1 == ".#"* ]]; then
            nom build "$@"
        # using nix build with nixpkgs is very slow as it has to copy nixpkgs to the store
        elif [[ $(pwd) =~ /nixpkgs$ ]]; then
            nix-build -A "$1"
        # dotfiles, build local package
        elif [[ $(pwd) =~ /dotfiles$ ]] && [[ -d "./packages/$1" ]]; then
            nom build ".#$1"
        # nix repo, build package within flake
        elif [[ -f flake.nix ]]; then
            nom build ".#$1"
        else
            nbuild "$@"
        fi
      '';
    };
    # build and run local package if possible, otherwise run from nixpkgs
    nr = ''
      if [ "$#" -eq 0 ]; then
          echo "no package specified."
          exit 1
      fi

      # assume building packages in local nixpkgs if possible
      src="nixpkgs"
      if [[ $(pwd) =~ /nixpkgs$ ]]; then
          src="."
      # dotfiles, custom package exists, build it
      elif [[ $(pwd) =~ /dotfiles$ ]] && [[ -d "./packages/$1" ]]; then
          src="."
      # flake
      elif [[ -f flake.nix ]]; then
          src="."
      fi

      if [ "$#" -eq 1 ]; then
          nix run "$src#$1"
      else
          nix run "$src#$1" -- "''${@:2}"
      fi
    '';
    npath = ''
      if [ "$#" -eq 0 ]; then
          echo "no package specified."
          exit 1
      fi

      PKG_DIR=$(nix eval --raw "nixpkgs#$1.outPath")
      if [ -e "$PKG_DIR" ]; then
          echo "$PKG_DIR"
      else
          # path not found, build it
          nix build "nixpkgs#hyprland" --print-out-paths | awk '{ print length, $0 }' | sort -n -s | cut -d" " -f2- | head -n1
      fi
    '';
    ynpath = pkgs.writeShellApplication {
      name = "ynpath";
      runtimeInputs = with pkgs; [
        yazi
        custom.shell.npath
      ];
      text = ''yazi "$(npath "$@")"'';
    };
    # what depends on the given package in the current nixos install?
    nix-depends = pkgs.writeShellApplication {
      name = "nix-depends";
      runtimeInputs = with pkgs; [custom.shell.npath];
      text = ''
        if [ "$#" -eq 0 ]; then
            echo "package not found."
            exit 1
        fi

        parent="/run/current-system"
        child="$(npath "$1")"

        if [ "$#" -eq 2 ]; then
          parent="$(npath "$1")"
          child="$(npath "$2")"
        fi

        nix why-depends "$parent" "$child"
      '';
    };
    json2nix = pkgs.writeShellApplication {
      name = "json2nix";
      runtimeInputs = with pkgs; [
        hjson
        nixfmt
      ];
      text = ''
        json=$(cat - | hjson -j 2> /dev/null)
        nix eval --expr "lib.strings.fromJSON '''$json'''" | nixfmt -q
      '';
    };
    yaml2nix = pkgs.writeShellApplication {
      name = "yaml2nix";
      runtimeInputs = with pkgs; [
        yq
        nixfmt
      ];
      text = ''
        yaml=$(cat - | yq)
        nix eval --expr "lib.strings.fromJSON '''$yaml'''" | nixfmt -q
      '';
    };
  };

  programs = {
    nix-index.enable = true;
  };

  custom.persist = {
    home = {
      cache = [".cache/nix-index"];
    };
  };
}
