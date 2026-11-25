{...}: {
  programs = {
    yt-dlp = {
      enable = true;
      settings = {
        add-metadata = true;
        no-mtime = true;
        # format = "best[ext=mp4]";
        sponsorblock-mark = "all";
        output = "%(title)s.%(ext)s";

        # pull session cookies from the live librewolf profile so
        # members-only content is accessible (yt-dlp handles the sqlite
        # lock gracefully even while the browser is running)
        cookies-from-browser = "firefox:/home/rot/.librewolf/rot";

        # post-live/members-only VODs ("Post-Live Manifestless mode") need
        # a PO token; without a token provider configured, yt-dlp silently
        # drops those formats and reports a misleading "live event has
        # ended" error. This keeps them instead of dropping them.
        extractor-args = "youtube:formats=missing_pot";
      };
    };
  };

  home.shellAliases = {
    yt = "yt-dlp";
    ytdl = "cd ~/Downloads && yt-dlp -a ~/Desktop/yt.txt";
    ytaudio = "yt --audio-format mp3 --extract-audio --concurrent-fragments 16";
    # Same as ytaudio, but splits the download into separate files per
    # chapter/segment (native YouTube chapters, or SponsorBlock-derived
    # ones via the global sponsorblock-mark=all setting above) instead of
    # one combined file. "chapter:" is yt-dlp's special output-template
    # prefix that only controls the per-segment split filenames; segment
    # name comes first, then the video title, per the requested order.
    # The leading "%(title)s/" nests all the segment files under a folder
    # named after the video. %(section_number)s (1-indexed, matches real
    # chapter order) is prefixed so files sort correctly - song-title
    # alphabetical order doesn't match actual playback order.
    # --split-chapters keeps the merged whole-video file by default
    # alongside the segments (no dedicated flag to disable that); --exec
    # deletes it after the fact instead. Verified via a real test download
    # that --exec's default "after_move" timing runs after split-chapters
    # has already sliced the segments, so this doesn't race/break the split.
    ytaudiosegments = "yt --audio-format mp3 --extract-audio --concurrent-fragments 16 --split-chapters --exec \"rm -- {}\" -o \"chapter:%(title)s/%(section_number)s - %(section_title)s - %(title)s.%(ext)s\"";
    ytsub = "yt --write-auto-sub --sub-lang='en,eng' --convert-subs srt";
    ytplaylist = "yt --output '%(playlist_index)d - %(title)s.%(ext)s'";
  };
}
