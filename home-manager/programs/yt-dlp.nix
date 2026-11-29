{pkgs, ...}: {
  home.packages = [
    pkgs.deno
  ];

  programs = {
    yt-dlp = {
      enable = true;

      settings = {
        add-metadata = true;
        no-mtime = true;

        # YouTube JavaScript challenge solver.
        js-runtimes = "deno";
        remote-components = "ejs:github";

        # format = "best[ext=mp4]";
        sponsorblock-mark = "all";
        output = "%(title)s.%(ext)s";

        # Pull session cookies from the live LibreWolf profile
        # for authenticated and members-only content.
        cookies-from-browser = "firefox:/home/rot/.librewolf/rot";

        # Retain formats requiring a PO token.
        extractor-args = "youtube:formats=missing_pot";
      };
    };
  };

  home.shellAliases = {
    yt = "yt-dlp";

    ytdl = "cd ~/Downloads && yt-dlp -a ~/Desktop/yt.txt";

    ytaudio = "yt --audio-format mp3 --extract-audio --concurrent-fragments 16";

    # Download audio and split into individual chapters.
    # Create a separate directory named after each video.
    # Prefix filenames with zero-padded chapter numbers.
    # Delete the combined MP3 only once it's actually been split (--exec
    # defaults to "after_move", firing after SplitChapters runs - but
    # SplitChapters silently no-ops with "Chapter information is unavailable"
    # on any video with no chapters, per yt_dlp/postprocessor/ffmpeg.py's
    # FFmpegSplitChaptersPP.run(), WITHOUT creating the per-video folder. A
    # bare "rm -- {}" would then delete the only copy with nothing split out
    # to replace it - confirmed live against a chapterless video. Guard it by
    # only deleting once that folder actually exists.
    ytaudiosegments = "yt --audio-format mp3 --audio-quality 0 --extract-audio --concurrent-fragments 16 --split-chapters --exec 'd={}; dir=\"\${d%.mp3}\"; [ -d \"$dir\" ] && rm -- \"$d\"' -o \"chapter:%(title)s/%(section_number)02d - %(section_title)s - %(title)s.%(ext)s\"";

    ytsub = "yt --write-auto-sub --sub-lang='en,eng' --convert-subs srt";

    ytplaylist = "yt --output '%(playlist_index)d - %(title)s.%(ext)s'";
  };
}
