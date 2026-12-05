{ config, lib, pkgs, ... }:
{
  programs = {
    zathura = {
      enable = true;
      mappings = {
        u = "scroll half-up";
        d = "scroll half-down";
        D = "toggle_page_mode";
        r = "reload";
        R = "rotate";
        K = "zoom in";
        J = "zoom out";
        p = "print";
        i = "recolor";
      };
      extraConfig = ''
        include "${config.xdg.cacheHome}/wallust/zathurarc"
      '';
      options = {
        statusbar-h-padding = 0;
        statusbar-v-padding = 0;
        page-padding = 1;
        adjust-open = "best-fit";
        recolor = false; # invert by default
        # Skip recoloring inside detected image regions (zathura/render.c:
        # "If it's inside an image don't recolor") - without this, the `i`
        # recolor toggle inverts embedded images along with the page
        # background/text, turning illustrations into negatives. Confirmed
        # via source: image regions come from the generic
        # zathura_page_images_get() API every backend plugin (including
        # zathura-pdf-mupdf) implements, so this works for EPUB too, not
        # just PDF.
        recolor-reverse-video = true;
        selection-clipboard = "clipboard";
        scroll-step = 20; # default is 40, felt too large per scroll tick
      };
    };
  };
  home.packages = [ pkgs.kdePackages.okular pkgs.jabref ];

  custom.persist.home.files = [
    ".config/okularpartrc"
    ".config/okularrc"
    ".local/share/jabref"
    # last-read position/zoom/bookmarks history - without this it's on
    # ephemeral root and gets wiped every reboot
    ".local/share/zathura/bookmarks.sqlite"
  ];

  custom.wallust.templates.zathurarc = lib.mkIf config.programs.zathura.enable {
    text = ''
      set default-bg                  "{{color0}}"
      set default-fg                  "{{color10}}"

      set statusbar-fg                "{{color10}}"
      set statusbar-bg                "{{color0}}"

      set inputbar-bg                 "{{color0}}"
      set inputbar-fg                 "{{color15}}"

      set notification-bg             "{{color0}}"
      set notification-fg             "{{color15}}"

      set notification-error-bg       "{{color0}}"
      set notification-error-fg       "{{color1}}"

      set notification-warning-bg     "{{color0}}"
      set notification-warning-fg     "{{color1}}"

      set highlight-color             "{{color3}}"
      set highlight-active-color      "{{color4}}"

      set completion-bg               "{{color10}}"
      set completion-fg               "{{color4}}"

      set completion-highlight-fg     "{{color15}}"
      set completion-highlight-bg     "{{color4}}"

      set recolor-lightcolor          "{{color0}}"
      set recolor-darkcolor           "{{color15}}"

      set recolor                     "false"
      set recolor-keephue             "false"
    '';
    target = "${config.xdg.cacheHome}/wallust/zathurarc";
  };
}
