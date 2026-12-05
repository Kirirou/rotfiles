{pkgs, ...}: let
  # yt-dlp's --split-chapters just ffmpeg-stream-copies each segment out of
  # the merged file, inheriting its container-level ID3 tags verbatim - so
  # every chapter file ends up with Title = the WHOLE VIDEO's title, not its
  # own chapter title (confirmed: FFmpegSplitChaptersPP writes each segment
  # via real_run_ffmpeg with no per-chapter metadata rewrite, and chapter
  # files are never passed back through yt-dlp's own postprocessor chain as
  # separate info dicts, so no --parse-metadata/--exec stage ever sees them
  # individually). Fix it after the fact: each chapter filename already
  # encodes "NN - Chapter Title - Video Title.mp3" (see ytaudiosegments'
  # output template below), so recover the real title/album/track from the
  # filename itself and rewrite just the ID3 tags - never touch the
  # filename.
  retagChapterSegments = pkgs.writers.writePython3Bin "retag-chapter-segments" {
    libraries = [ pkgs.python3Packages.mutagen ];
  } ''
    import os
    import sys

    from mutagen.easyid3 import EasyID3
    from mutagen.id3 import ID3NoHeaderError


    def retag(video_dir):
        video_title = os.path.basename(video_dir)
        suffix = f" - {video_title}.mp3"
        for name in sorted(os.listdir(video_dir)):
            if not name.endswith(suffix):
                continue
            stem = name[: -len(suffix)]  # "NN - Chapter Title"
            if " - " not in stem:
                continue
            track, chapter_title = stem.split(" - ", 1)
            path = os.path.join(video_dir, name)
            try:
                tags = EasyID3(path)
            except ID3NoHeaderError:
                tags = EasyID3()
                tags.save(path)
                tags = EasyID3(path)
            tags["title"] = chapter_title
            tags["album"] = video_title
            tags["tracknumber"] = track.strip()
            tags.save(path)


    if __name__ == "__main__":
        # Called either from yt-dlp's --exec with the merged file's path
        # (dir = path minus ".mp3"), or directly with a video folder.
        target = sys.argv[1]
        video_dir = target[:-4] if target.lower().endswith(".mp3") else target
        if os.path.isdir(video_dir):
            retag(video_dir)
  '';
in {
  home.packages = [
    pkgs.deno
    retagChapterSegments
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
    # Fix each chapter file's ID3 title/album/track (see
    # retagChapterSegments above - --split-chapters leaves every chapter's
    # Title tag as the whole video's title otherwise), then delete the
    # combined MP3 only once it's actually been split (--exec defaults to
    # "after_move", firing after SplitChapters runs - but SplitChapters
    # silently no-ops with "Chapter information is unavailable" on any video
    # with no chapters, per yt_dlp/postprocessor/ffmpeg.py's
    # FFmpegSplitChaptersPP.run(), WITHOUT creating the per-video folder. A
    # bare "rm -- {}" would then delete the only copy with nothing split out
    # to replace it - confirmed live against a chapterless video. Guard it by
    # only acting once that folder actually exists.
    ytaudiosegments = "yt --audio-format mp3 --audio-quality 0 --extract-audio --concurrent-fragments 16 --split-chapters --exec 'd={}; dir=\"\${d%.mp3}\"; [ -d \"$dir\" ] && { ${retagChapterSegments}/bin/retag-chapter-segments \"$d\"; rm -- \"$d\"; }' -o \"chapter:%(title)s/%(section_number)02d - %(section_title)s - %(title)s.%(ext)s\"";

    ytsub = "yt --write-auto-sub --sub-lang='en,eng' --convert-subs srt";

    ytplaylist = "yt --output '%(playlist_index)d - %(title)s.%(ext)s'";
  };
}
