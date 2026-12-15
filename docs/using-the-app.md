# Using the app

[← Documentation index](README.md)

## Ripping a disc

1. **Load a disc.** Insert a DVD or Blu-ray and it loads automatically. You can also use *Load Disc ▸ Open Disc Folder / ISO
   Image*, or drop a folder or ISO image on the window.
2. **Pick titles.** Tick the titles to rip (playlists, on a Blu-ray). The longest title is selected for you. Titles under
   30 seconds, which are usually menus, are hidden.
3. **Choose languages** for sound and subtitles (see [Audio and subtitle languages](#audio-and-subtitle-languages)), and use
   **Edit** to trim, crop, adjust colour, add a watermark or take snapshots.
4. **Choose an output format** (the gear button opens encoder, quality, resolution, frame rate and audio settings), a
   **Save to** folder, and press **Rip Selected**.

While a rip runs, the footer shows its speed (for example "7.9× real time") and roughly how long is left, measured over
the last 20 seconds. The finished message says how long the rip took.

When a rip finishes without a failure, the disc is **ejected**. This applies only to a disc in a drive: an ISO image or a
folder stays loaded, and a cancelled or failed rip leaves the disc in. Switch it off under *Preferences ▸ After a rip*.

## The stage box

While the app reads a disc, rips or ejects, a **stage box** lists the steps so far with the time each took, and shows the
step that is running with what it is doing:

- Loading: *Opening the disc, Reading titles and chapters, Checking for copy protection, Unlocking with libdvdcss*
  (fetching a disc's keys can take a minute or more on some drives).
- Ripping: *Getting the drive ready, Analysing the video and sound, Reading the disc and encoding, Adding subtitles*.
  *Getting the drive ready* is the wait for anything else that is still reading the disc, such as a preview picture.

It stands in the middle of the window while a disc loads and above the footer during a rip. With `DVDRIPPER_DEBUG=1` the same
steps are printed as `[stage]` lines.

## Ejecting

The ⏏ button next to the disc's name closes the disc and ejects it. The same is available as *File ▸ Eject Disc* (⌘E) and
*Load Disc ▸ Eject …*.

macOS refuses to eject a disc while a program holds the drive open. DVD Ripper therefore lets go of libdvdread and libdvdcss
after a few idle seconds (it reopens the disc for the next read, which takes a moment on a scrambled disc), and it closes a
disc that was ejected from Finder or with the drive's button. A disc that is being ripped cannot be ejected until the rip
ends or is cancelled.

## Audio and subtitle languages

Above the title list, **Audio** and **Subtitles** have one button per language found on the disc. Tick the ones you want,
for every title at once. Each title also has two menus (audio and subtitles) for fine-tuning single tracks, such as a
commentary track, which is left out unless you tick it.

- **Audio:** every ticked track is kept in the file, tagged with its language, and the first track is the default. MP4,
  MKV, MOV, WebM and AVI hold several tracks; other formats keep the first only (the bar says so). At least one audio track
  always stays.
- **Subtitles:** MKV only. Each ticked track is added as a subtitle track with its language. Tracks that the disc marks as
  "forced" are flagged as forced (a DVD marks them; a Blu-ray playlist does not).
- DVD and Blu-ray subtitles are small pictures, not text. Plex can show them, but players that cannot render pictures make
  the server burn them into the video, which means transcoding. Text (SRT) subtitles would need OCR, which DVD Ripper does
  not do.
- Your language choices are remembered for the next disc. Merged files have no subtitles, since a merge has no per-title
  tracks.

## Naming files for Plex

Tick **Name for Plex**, enter the movie's title and year, and the rip is saved the way Plex expects movies:

```
Movies/Jericho (2006)/Jericho (2006).mkv
Movies/Jericho (2006)/Other/Title 02.mkv        further titles from the same disc, as extras
```

- The title is filled in from the disc's name; correct it and add the year (Plex matches best with it). A line under the
  fields shows the exact path before you rip.
- Point **Save to** at the folder that *contains* your Plex `Movies` folder, or at `Movies` itself. The app does not create
  `Movies/Movies`.
- With several titles ticked, the longest becomes the movie and the others go into `Other`, a folder Plex reads as extras.
  **Merge into one file** produces a single movie file instead.
- Ripping the same movie again never overwrites: the new file becomes `Title (Year) - 2.mkv`, which Plex shows as another
  version.
- Characters that file systems or Plex dislike are cleaned up: "Star Wars: A New Hope" becomes "Star Wars - A New Hope".
- Plex naming applies to video formats only, not to audio files or ISO and folder copies. MKV or MP4 with H.264 plays on
  nearly every Plex client.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘O | Open Disc Folder… |
| ⇧⌘O | Open ISO Image… |
| ⌘E | Eject Disc |
