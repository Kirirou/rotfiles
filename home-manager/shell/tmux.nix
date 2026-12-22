{ config, pkgs, ... }: let
  inherit (config.custom) terminal;
in {
  # Hard-disables zellij's "Welcome to Zellij" first-run setup wizard (the
  # "Make Zellij your Default Terminal" / "Set up keybindings" dialog) at the
  # source. show_startup_tips/show_release_notes above don't touch this - it's
  # a separate "desktop integration" check that nags because the running
  # binary lives in /nix/store (a path that changes on every rebuild, so it
  # never looks "permanently installed" to zellij's own heuristic, no matter
  # what gets written to ~/.local/share/zellij/desktop_integration.json).
  # Confirmed via `strings $(which zellij)` turning up ZELLIJ_DESKTOP_INTEGRATION,
  # and https://zellij.dev/documentation/desktop-setup.html documenting
  # "off" as "never offers desktop items".
  home.sessionVariables.ZELLIJ_DESKTOP_INTEGRATION = "off";

  programs.zellij = {
    enable = true;
    enableBashIntegration = false;
    enableFishIntegration = false;
    settings = {
      theme = "gruvbox-dark";
      on_force_close = "detach";
      simplified_ui = false;
      default_shell = "fish";
      show_startup_tips = false;
      show_release_notes = false;
      pane_frames = false;
      default_layout = "default";
      copy_command = "wl-copy";
      # Match kitty's scrollback_lines = 10000.
      scroll_buffer_size = 10000;
      # Match kitty's copy_on_select = "clipboard" (copy-to-clipboard on
      # selection, rather than requiring an explicit copy keypress).
      copy_on_select = true;
      ui = {
        pane_frames = {
          hide_session_name = false;
          rounded_corners = true;
        };
      };
      # `zellij-terminal` (the standalone GUI terminal binary this package
      # also ships, "zellij terminal" / `Open a session in the Zellij
      # terminal, without another terminal emulator") is a DIFFERENT program
      # from the classic `zellij` multiplexer configured above - it's a real
      # terminal emulator in its own right (like kitty), so it gets its own
      # font/size/padding/opacity settings, matching home-manager/programs/
      # kitty.nix's `terminal.*` values, plus the same font-size-change
      # keybinds already set up for kitty (ctrl+shift+minus/^/0).
      #
      # Unlike kitty (which matches the physical/unshifted keysym name plus
      # a separate Shift flag), zellij's own key chords match the character
      # actually produced once Shift is applied, with no explicit "Shift"
      # token - confirmed by its shipped default (`zoom_in_keys "Ctrl ="
      # "Ctrl +"`, no "Shift" even though + is shifted =). Porting kitty's
      # literal key names ("Ctrl Shift ^"/"Ctrl Shift -") verbatim never
      # matched anything, hence the "stopped working after rebuild" symptom.
      # On this host's jp xkb layout (xkeyboard-config's jp symbols file:
      # key <AE11> "-" key is [minus, equal], key <AE12> "^" key is
      # [asciicircum, asciitilde]), Shift+minus actually sends "=" and
      # Shift+^ sends "~"; the 0 key has no second level (Shift+0 stays
      # "0"), so that one was already correct.
      terminal = {
        font = terminal.font;
        font_size = terminal.size;
        padding = terminal.padding;
        opacity = builtins.fromJSON terminal.opacity;
        bell = "visual"; # matches kitty's enable_audio_bell = false
        # Confirmed via `wev` (raw Wayland key capture) exactly what this
        # jp-layout key produces: with Ctrl held but not Shift, the
        # minus/caret key sends keysym "minus"/"asciicircum" ("Ctrl -"/
        # "Ctrl ^", both below, and both confirmed working standalone).
        # Holding Shift too shifts the keysym to "equal"/"asciitilde" (same
        # physical key, JIS punctuation row) - but zellij still requires an
        # explicit "Shift" token in the chord whenever Shift is physically
        # down, it does NOT infer Shift from the character alone. The
        # previous "Ctrl Shift ^"/"Ctrl Shift -" entries paired the Shift
        # token with the *unshifted* character, a combination that can
        # never actually fire (confirmed broken live) - "Ctrl Shift ="/
        # "Ctrl Shift ~" (Shift token + the character Shift actually
        # produces) is the correct chord.
        zoom_in_keys = [ "Ctrl ^" "Ctrl Shift ~" ];
        zoom_out_keys = [ "Ctrl -" "Ctrl Shift =" ];
        zoom_reset_keys = [ "Ctrl 0" "Ctrl Shift 0" ];
      };
    };
  };
  xdg.configFile."zellij/v2h.swap.kdl".source = ./v2h.swap.kdl;

  systemd.user.services.zellij = {
    Unit = {
      Description = "Zellij session";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.zellij}/bin/zellij attach --create-background main";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  programs.fish.interactiveShellInit = ''
    if test -z "$ZELLIJ"
      set _zj_adjs brave calm cool dark fast fierce free grand jolly kind lone neat quick sharp silent sleek slim smug soft stern swift tidy wild wise
      set _zj_nouns bear cat crane deer dove duck eagle elk falcon fox hawk heron jay kite lark lynx owl panda raven robin seal swan wolf wren
      set _zj_adj $_zj_adjs[(random 1 (count $_zj_adjs))]
      set _zj_noun $_zj_nouns[(random 1 (count $_zj_nouns))]
      zellij --session "$_zj_adj-$_zj_noun"
    end
  '';

  programs.tmux = {
    enable = true;
    prefix = "C-b";
    terminal = "tmux-256color";
    mouse = true;
    keyMode = "vi";
    escapeTime = 0; # no delay for esc key press
    baseIndex = 1; # index panes and windows from 1
    customPaneNavigationAndResize = true; # use vim keys to navigate panes
    extraConfig = ''
      # Saner splitting.
      bind v split-window -h
      bind s split-window -v

      # 16 million colors please
      set -ga terminal-overrides '*:Ss=\E[%p1%d q:Se=\E[ q'

      # Activity
      setw -g monitor-activity off
      set -g visual-activity off

      # Automatically set window title
      setw -g automatic-rename on
      set -g set-titles on

      # Cleaner status bar
      set -g status-style bg=default
      # set -g status-position top

      set -g status-left ""
      set -g status-right ""

      set -g pane-border-style bg=default,fg=colour8
      set -g pane-active-border-style bg=default,fg=colour7

      set -g message-style bg=colour8,fg=colour0

      setw -g window-status-format "#[fg=colour7,nobold,nounderscore,noitalics] #[fg=colour7] #W #[fg=colour0,nobold,nounderscore,noitalics]"
      setw -g window-status-style bg=default,fg=colour7

      setw -g window-status-current-style bg=default,fg=colour7
      setw -g window-status-current-format "#[fg=colour0,nobold,nounderscore,noitalics] #[fg=colour4] #W #[fg=colour0,nobold,nounderscore,noitalics]"

      setw -g window-status-activity-style fg=colour8
    '';
  };
}
