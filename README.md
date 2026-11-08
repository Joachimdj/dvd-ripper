# DVD Ripper for Mac

A native macOS app (SwiftUI) that rips DVDs and Blu-rays, disc folders and ISO images to video or audio files,
modelled on AnyMP4 DVD Ripper for Mac: load a disc, tick the titles, pick a format, press **Rip Selected**.

It reads the disc itself (its own DVD-Video and Blu-ray parsers) and hands the picture and sound to your installed
**ffmpeg** for conversion.

## Copy-protected DVDs

Most commercial DVDs are scrambled with CSS. DVD Ripper does not contain any decryption of its own. Instead it uses
the open-source **libdvdread** and **libdvdcss** libraries (from VideoLAN, the same ones VLC and HandBrake use) when
they are installed, and reads the disc through them:

```bash
brew install libdvdread libdvdcss
```

The app finds them at run time, so there is nothing to configure. When a disc is scrambled and the libraries
are present, the header shows **Unlocked with libdvdcss** and everything works as on any other disc (ripping,
previews, ISO and folder copies). If they are missing, or the disc still can't be unlocked, a banner says so and
the Rip button stays disabled; **Check again** re-reads the disc after you install them. The app also checks that
what comes back looks like real video, so a wrong key can't silently produce a damaged rip. (That check counts MPEG start codes:
wrongly unscrambled data has almost none, real video at a high bitrate has them in only a minority of sectors; the first
version of the check wanted most sectors to have one and refused a genuine Sony disc whose unscrambled data had 13%.)

Whether you may unlock a disc you own depends on your country. As far as I know Danish law does not allow
circumventing copy protection even for a private copy, so that is your call to make.

If a disc won't unlock, run the app from Terminal once to see what it decided (it now says which test failed and why, for
example `through libdvdread: 134 video sectors in the sample, only 18 hold a start code`):

```bash
DVDRIPPER_DEBUG=1 "build/DVD Ripper.app/Contents/MacOS/DVDRipper"
build/dvdtool libs                 # are the libraries found?
```

The check that the disc came out unscrambled reads only sectors the film itself plays (the cells of its longest
title in each title set), four places spread over it. It does not read the start of a VOB file, menus or padding: some
discs make those unreadable on purpose (the start of the film's VOB on one disc: its cells begin at sector 512), and a drive
spends minutes retrying each sector it cannot read, during which the disc cannot be ejected. An earlier version read the first
sector of every title set and called such a disc "could not be unlocked".

### When a rip fails

A title that could not be ripped shows a red **Failed ⓘ** mark. Clicking it opens an explanation: *what happened* in plain
words, *what to try*, the format and settings in use, and (for ffmpeg errors) the technical details, with **Copy details** to
paste into a message. After a rip with a failure the summary line also has a **Why?** button that opens the same panel. Every
failure is also appended to `~/Library/Logs/DVD Ripper/failures.log` (**Show log** in the panel), so it can be read later.
The command line prints the same *What to try* list under its error. Scripted test runs write no log.

### When the drive stalls

A drive that retries a damaged spot does not answer for minutes (three or more on the drive this was tried with), and the app
reads the disc one request at a time, so everything else waits behind it, including a rip that has just been started.
The app says so instead of showing a silent "Starting…": *"The drive has been retrying one read for 2 min 10 s, probably at a
damaged spot…"*, under the disc's name or in the footer. After 15 seconds of that it also stops making preview pictures on
that disc ("Previews paused"), since each one is a read at an arbitrary place, and it never makes previews while a rip is
starting. A preview that is still being made when the rip starts is cut off at once, since the drive reads one thing at a
time and a preview that went on took half of its speed from a rip for the first minutes (0.6× real time instead of 1.7×);
the pictures that are missing are made after the rip. (`DVDRIPPER_RIP_DELAY=<s>` starts a scripted rip that long after the
disc has loaded, to test this.) The wait itself cannot be shortened or cancelled: the request is inside the drive. (Cancel still stops the rip.)
The preview/trim seek gives up at the first unreadable spot and reads from the start of the cell instead of probing a dozen
more. A sector that cannot be read when the disc is first checked no longer makes the disc "copy-protected": through
libdvdread that means damage, so the rip decides (skip it, or stop with the explanation); only a disc where *nothing* can
be read, or whose data comes out scrambled, is reported as locked.

### Gaps between the video blocks

A DVD's film is a chain of video blocks (VOBUs, about half a second each), and the navigation pack that opens each block says
where the block ends and where the next one begins. A player follows those pointers. Some discs hide stretches of deliberately
unreadable sectors *between* blocks, where a player never looks but a program that reads straight through the file runs into
them. DVD Ripper handles that without any setting: when a read fails, the stretch is re-read sector by sector, and a sector that
lies between two blocks by the pointers (checked: the next block's back pointer must lead back) is not damage. The reader goes on
at the next block and from then on follows the pointers, so it never asks the drive for a gap again. At the end the summary says
how many such sectors were passed over ("not part of the film"). A sector inside a block is damage, and is skipped or stops the
rip as described below. If the pointers don't check out, the reader falls back to reading in sequence.
`dvdtool navwalk <disc> [--title N] [--steps K]` shows what a disc's pointers say (block sizes, gaps, whether back pointers agree).
The layout of the navigation data (DSI offsets) is from libdvdread's description; it was tested on synthetic discs only.

### Damaged discs

If the drive cannot read part of the film (a dirty or scratched disc, or a part made unreadable on purpose) it retries for
minutes (about three on the drive this was tried with) and then gives up on that sector. By default a rip may then leave
out up to **10** unreadable sectors and go on (*Preferences ▸ Damaged DVDs*, or `dvdtool rip … --skip N`; 0 stops at the
first, with "The drive could not read sector N of title set M"):

- Only the sectors the drive fails on are left out (one 2 KB pack each, so a short glitch in picture or sound); the stretch is
  re-read sector by sector and the next few thousand sectors in small pieces, since damage comes in patches. A sector that
  failed once is not asked for again.
- A hole in the sound is filled with silence, so the sound after it stays in step with the picture (checked against a clean rip).
- More than the limit stops the reading, with the reason. A rip that had got at least 30 seconds and 5 % into the film does
  not throw that away: ffmpeg is given the end of its input and finishes a proper file from what was read, which is saved as
  `Title - incomplete.mkv` (with Plex naming `Movie (Year) - incomplete.mkv`, another version of the movie). The title is marked
  orange *Incomplete*, an alert says how far the file reaches (its own length, measured) and what to do (clean the disc and
  rip again, set the end of the title before the damage under *Edit*, or raise the limit), and the disc is left in the drive.
  A rip that stops sooner than that fails and leaves no file, as before. (A rip that reached 98.6 % of a film once threw the whole
  hour away.)
- At the end the rip says where it happened: an alert in the app (and an orange "Done, with gaps" mark on the title), a
  `WARNING` line on the command line. Places are given as times in the finished file ("about 0:19 (sector 1500)"); the time
  is an estimate, spread evenly over the cell the sector is in, and was within a second of the real place in the test.
- Each skipped sector costs the drive its minutes of retrying, so a badly damaged disc takes very long; the limit bounds that.
  Cancelling waits for the drive's current attempt to end. Previews and thumbnails never skip.
- Blu-ray discs are not read this way: an unreadable file stops the rip.

Unlocking a disc in a drive needs a real drive and a real disc. Everything around it is tested (see below), but
the unlocking itself is done by libdvdcss and I could not try it on a scrambled disc.

## Blu-ray

Blu-ray discs, Blu-ray folders (a folder that contains `BDMV`, or `BDMV` itself) and Blu-ray ISO images load the same
way as DVDs and work the same way: title list, audio and subtitle languages, MKV or MP4 output, trims and edits,
Plex naming, merge, speed readout. What differs:

- **Titles are playlists** (`BDMV/PLAYLIST/*.mpls`), listed as "Playlist 00800" with duration, chapters, picture size
  and the number of clips. Duplicates (the same clips), loops (the same stretch twice) and anything under a second are
  hidden; `dvdtool scan --all` lists them with the reason. Some discs ship hundreds of look-alike playlists to hinder
  copying: those are all listed, the film is usually the longest, and the thumbnails help. That is not solved.
- **Sound** is AC-3, E-AC-3, DTS, DTS-HD, TrueHD or LPCM, and each track is labelled with its language. The
  Original format keeps every track as it is (LPCM becomes FLAC, because Matroska has no tag for Blu-ray LPCM);
  the encoding formats keep the channel layout (AC-3 surround, 640 kbit/s) instead of downmixing to stereo. A disc
  does not say which track is a commentary, so none is marked.
- **Subtitles** are PGS pictures. They are copied into the MKV as they are, with their language, so they stay
  selectable in Plex. There is no OCR, and a disc does not mark its forced tracks in the playlist, so none is flagged forced.
- **Formats:** with a Blu-ray loaded the *Blu-ray* group is listed first and chosen the first time: *MKV · Original, no
  re-encode* (picture, sound and subtitles exactly as on the disc, as fast as the disk reads), H.264 and H.265 at
  1080p with software or hardware (VideoToolbox) encoding, MP4 H.264, and folder / ISO copies of discs that are not
  encrypted. DVD and Blu-ray remember their own last format.
- **Speed and size.** 1080p is about five times the picture of a DVD and takes far longer to encode; the footer shows
  the real speed ("2.1× real time") and the time left, measured over the last 20 seconds. Hardware encoding is several
  times faster than software at the price of larger files for the same quality. *Original* is as big as the film on the
  disc (20 to 40 GB). Hardware bitrates follow the picture size (about 11 Mbit/s H.264 or 7.5 Mbit/s H.265 for 1080p).
  Measured numbers are below.
  *Measured on this Mac (Apple M3 Max) with a synthetic 1080p test disc, 110 s of picture:* Original 0.5 s (about 490 MB/s
  off the SSD, over 200× real time); hardware H.264 7.4 s (about 15× real time); hardware H.265 7.6 s (about 15×);
  software H.264 (x264, medium, CRF 19) 30 s (about 3.6×). The test picture is a clean pattern and far easier to
  encode than film, and a real disc is read from an optical drive at a fraction of the SSD's speed, so expect real
  discs to be slower, software encoding most of all (possibly around real time). The footer's readout shows the truth.
- **Trims in Original mode** start at the first keyframe after the time you set (up to a second or two later), as for
  DVDs; every encoding format cuts at the frame. Chapters, trims, crop, colour, watermark and snapshots work as before.
- Multi-angle items play angle 1. Playlists that join several clips are played as one stream: the clips' time stamps are
  joined into one time line, sound and subtitles are cut at the item boundaries, and a seamless join stays seamless.
  Merging two Blu-ray titles into one file assumes they have the same streams.
- Not supported: Java menus and BD-J extras, text subtitles, 3D, and the two protections named below.

### Encrypted Blu-rays (AACS)

Nearly all commercial Blu-rays are encrypted with AACS. DVD Ripper contains no decryption of its own and **no keys**.
It uses the open-source **libaacs** library (from VideoLAN), found at run time like libdvdread, together with a key
file, `KEYDB.cfg`, that **you supply**. The app does not download, bundle or invent keys.

```bash
brew install libaacs               # libaacs 0.12.0 from Homebrew core, with libgcrypt, libgpg-error and json-c; about 7 MB
```

Put your `KEYDB.cfg` at `~/Library/Preferences/aacs/KEYDB.cfg` (where libaacs itself looks on macOS; `/Library/Preferences/aacs/`
and `~/.config/aacs/` work too), or choose it in the app
(*Choose KEYDB.cfg…* in the banner or in Preferences) or with `dvdtool --keydb`. With the library and a key for the disc,
the header shows **Unlocked with libaacs** and ripping works as on any other disc; every decrypted unit is checked
to be valid video data, so a wrong key can never produce a damaged rip. Otherwise a banner says what is missing
(library, key file, or a key for this disc, with the disc's ID as KEYDB.cfg files it) and the Rip button stays disabled.
`build/dvdtool libs` shows what was found.

**Ultra HD Blu-rays** (AACS 2.0) and discs with **BD+** are recognised and declined, with a message: DVD Ripper cannot
decrypt the first and cannot undo the second (a copy would have damaged pictures).

The legal side is yours to judge, as with DVDs: whether you may unlock a disc you own depends on your country. As far
as I know Danish law does not allow circumventing copy protection even for a private copy.

Folder and ISO copies are for discs that are not encrypted (an encrypted disc is decrypted on the way to an MKV, but a
copy of its files would still be encrypted).

**What was checked against the real libaacs and what was not.** libaacs 0.12.0 is installed on the Mac this was built on.
Its header and exported symbols were compared with the code that loads it: the calls (`aacs_init` and `aacs_open_device`,
with `aacs_open2` as the fallback for older versions; `aacs_decrypt_unit`, `aacs_select_title`, `aacs_close`,
`aacs_error_str`), the error codes (-1 to -10, including "unsupported AACS version" for Ultra HD) and where it looks for
`KEYDB.cfg` on macOS. A disc with placeholder AACS files is rejected by the real library as "Corrupt disc" and shown as
such. Two things the real library showed were fixed: it opens a disc even when it holds no key for it and only the first
decryption fails (so "no key file" and "no key for this disc" are told apart after that), and it writes its log to
stderr (now quiet unless `DVDRIPPER_DEBUG` is set; its own `AACS_DEBUG_MASK` is left alone).
**Not tried:** the key lookup and the decryption with the real library, which need a real disc and keys, and a real
Blu-ray drive; a stand-in library tests the rest of the plumbing (see *Testing*). Whether a particular USB drive reads
Blu-ray at all is for the disc and drive to decide; a disc that macOS cannot mount cannot be loaded (copy it to a folder or
image with another tool first).

## Run it

```bash
Tools/build_app.sh          # builds build/DVD Ripper.app (about two minutes the first time)
open "build/DVD Ripper.app"
```

Requirements: macOS 13 or later, the Swift toolchain (Xcode or Command Line Tools), ffmpeg, and for protected discs
libdvdread and libdvdcss (DVD) or libaacs and your own KEYDB.cfg (Blu-ray):

```bash
brew install ffmpeg
brew install libdvdread libdvdcss      # only needed for copy-protected DVDs
brew install libaacs                   # only needed for AACS-encrypted Blu-rays (and you supply the KEYDB.cfg)
```

Your ffmpeg does not need Blu-ray support: DVD Ripper reads the disc itself and gives ffmpeg a plain stream.

`Tools/build_app.sh` signs the app with the first Apple Development / Developer ID certificate in your keychain
(or the one in `CODESIGN_IDENTITY`; `CODESIGN_IDENTITY=-` signs ad hoc). macOS will ask once for access to removable
volumes the first time you load a physical disc, and remembers the answer as long as the signature stays the same.
With an ad-hoc signature every rebuild is a new app to macOS, which asks again.

**The disc does not show up, or the red "macOS is not letting DVD Ripper read …" banner appears:** the permission for
removable volumes was refused or never answered (the dialog can be hidden behind other windows). Answer Allow, or
switch on Removable Volumes for DVD Ripper under System Settings ▸ Privacy & Security ▸ Files & Folders; the disc then
loads by itself when you return to the app. If DVD Ripper is not in that list, reset the question and open the app again:

```bash
tccutil reset SystemPolicyRemovableVolumes local.dvdripper.app
```

The command-line `dvdtool` is not affected: it runs with the permissions of the Terminal it is started from.

## Using it

While it reads a disc, rips or ejects, a **stage box** lists the steps so far with what each took, and the one that is
running with what it is doing: *Opening the disc, Reading titles and chapters, Checking for copy protection, Unlocking with
libdvdcss* (fetching the disc's keys can take a minute or more on some drives), and for a rip *Getting the drive ready,
Analysing the video and sound, Reading the disc and encoding, Adding subtitles*. It stands in the middle of the window
while a disc loads and above the footer during a rip. *Getting the drive ready* is the wait for anything else still reading
the disc, such as a preview picture. `DVDRIPPER_DEBUG=1` prints the same steps as `[stage]` lines.

1. **Load Disc**: insert a DVD or Blu-ray (it loads automatically), or use *Load Disc ▸ Open Disc Folder / ISO Image*, or
   drop a folder or ISO on the window.
2. Tick the titles to rip (playlists on a Blu-ray). The longest is selected for you; short ones (under 30 s, usually menus) are hidden.
   **Ejecting:** the ⏏ button next to the disc's name closes the disc and ejects it (also *File ▸ Eject Disc*, ⌘E, and
   *Load Disc ▸ Eject …*). While a disc is loaded macOS refuses to eject it if a program holds the drive open, so DVD Ripper
   lets go of libdvdread/libdvdcss after a few idle seconds (it reopens it for the next read, which takes a moment on a
   scrambled disc) and closes a disc that was ejected from Finder or with the drive's button. A disc that is being ripped
   cannot be ejected until the rip ends or is cancelled.
3. Choose the **languages** to keep for sound and subtitles (see below), and **Edit** if you want to trim, crop, adjust colour, add a watermark or
   take snapshots.
4. Choose an **output format** (gear button for encoder, quality, resolution, frame rate, audio settings),
   a **Save to** folder, and press **Rip Selected**.
   **When the rip has finished without a failure, the disc is ejected** (a disc in the drive only; an ISO image or a
   folder stays loaded, and a cancelled or failed rip leaves the disc in). Switch it off under *Preferences ▸ After a rip*.
   While it runs, the footer shows the speed (for example "7.9× real time") and about how long is left, measured over the
   last 20 seconds; the finished message says how long the rip took. A 2-hour film at 10× real time takes 12 minutes.

## For Plex

Tick **Name for Plex**, enter the movie's title and year, and the rip is saved the way Plex wants movies:

```
Movies/Jericho (2006)/Jericho (2006).mkv
Movies/Jericho (2006)/Other/Title 02.mkv        further titles from the same disc, as extras
```

- The title is filled in from the disc's name; fix it up and add the year (Plex matches best with it). A line under
  the fields shows the exact path before you rip.
- Point **Save to** at the folder that *contains* your Plex `Movies` folder, or at `Movies` itself (the app does not
  create `Movies/Movies`).
- With several titles ticked, the longest becomes the movie and the others go into `Other` (a folder Plex reads as
  extras). **Merge into one file** gives a single movie file instead.
- Ripping the same movie again never overwrites: the new file becomes `Title (Year) - 2.mkv`, which Plex shows as
  another version.
- Characters that file systems or Plex dislike are cleaned up: "Star Wars: A New Hope" becomes
  "Star Wars - A New Hope".
- It applies to video formats only, not to audio files or ISO/folder copies. MKV or MP4 with H.264 plays on
  nearly every Plex client.

## Audio and subtitle languages

Above the title list, **Audio** and **Subtitles** have one button per language found on the disc. Tick the ones you want,
for every title at once. Each title also has two menus (audio, subtitles) for fine-tuning single tracks, such as a
commentary track, which is left out unless you tick it.

- **Audio:** every ticked track is kept in the file, tagged with its language. In Plex you pick one from the audio
  menu while playing. The first track is the default. MP4, MKV, MOV, WebM and AVI hold several tracks; other formats keep
  the first only (the bar says so). At least one audio track always stays.
- **Subtitles:** MKV only. Each ticked track is added as a subtitle track with its language, and tracks the disc marks
  "forced" are flagged as forced (a DVD marks them; a Blu-ray playlist does not). They show up in Plex's subtitle menu.
- DVD and Blu-ray subtitles are small pictures, not text. Plex can show them, but players that cannot render pictures make the
  server burn them into the video, which means transcoding. A text (SRT) subtitle would need OCR, which this app
  does not do.
- Your language choices are remembered for the next disc. Merged files have no subtitles, since a merge has no
  per-title tracks.

## What it does, compared with AnyMP4

| AnyMP4 feature | Here |
| --- | --- |
| Disc, DVD folder, ISO input | Yes |
| Blu-ray disc, folder, ISO input | Yes: playlists as titles, PGS subtitles, 1080p; AACS-encrypted discs with libaacs and your own KEYDB.cfg (see *Blu-ray*) |
| Copy-protected (CSS) discs | Yes, through libdvdread and libdvdcss once installed (see above) |
| Title list with selection | Yes, with thumbnails, durations, chapters, aspect, PAL/NTSC |
| Video formats MOV, MP4, AVI, FLV, MKV, WebM, MPEG, WMV, 3GP, VOB, DivX, ASF | Yes (MP4 and MKV also in H.265; MKV also as a fast no-re-encode copy) |
| Audio formats MP3, WAV, OGG, M4A, WMA, AC3 | Yes, plus FLAC |
| Device presets (iPhone, iPad, iPod, Apple TV, Galaxy Tab, Surface, Nexus, HTC, Lumia, Xoom, ...) | Yes, as H.264/AAC profiles with sensible level and size caps |
| Rip to ISO / folder | Yes (UDF image / plain copy of `VIDEO_TS`; for Blu-ray, of `BDMV`, unencrypted discs only) |
| Trim | Yes, accurate to about a frame |
| Merge clips | Yes (titles joined in order; other titles are letterboxed to the first one's size) |
| Crop | Yes, with black-bar detection |
| Text or image watermark (position, opacity, size) | Yes |
| Brightness, contrast, saturation, hue | Yes, plus rotation and de-interlacing |
| Bitrate, resolution, encoder, frame rate, aspect ratio | Yes |
| Audio encoder, bitrate, sample rate, channels | Yes |
| Snapshots as BMP, JPG, GIF | Yes, plus PNG |
| Compare source and output | Side-by-side frame preview (not a video player) |
| "Acceleration technology" | Optional VideoToolbox hardware encoding for H.264/H.265 |
| Audio track choice | Yes, several tracks per file, with languages |
| Subtitle choice | Yes, as picture subtitles in MKV (VobSub from a DVD, PGS from a Blu-ray) |
| Chapters | Kept in MP4, MKV, MOV, WebM, M4A |

Not included: text subtitles (disc subtitles are pictures, and there is no OCR), a built-in video player, multi-angle selection (angle 1 is used),
Blu-ray menus and BD-J, Ultra HD and BD+ discs, and automatic updates.

## Command line

The same engine is available without the app:

```bash
build/dvdtool scan /Volumes/MY_DISC                    # titles, chapters, audio and subtitle tracks (also a Blu-ray)
build/dvdtool profiles                                 # output format ids
build/dvdtool rip /Volumes/MY_DISC --title 1 --profile mp4-h264 --out ~/Movies
build/dvdtool rip movie.iso --title 2 --start 60 --end 300 --crop 0,60,0,60 --watermark "My clip"
build/dvdtool rip movie.iso --merge 1,2 --profile mkv-h264
build/dvdtool rip movie.iso --title 1 --profile mkv-h264 --audio 0,1 --subs 0,2   # tracks by position in `scan`
build/dvdtool rip movie.iso --title 1 --plex "Jericho" --year 2006 --out /Volumes/Media   # Plex layout
build/dvdtool crop movie.iso --title 1 --at 300        # detect black bars

# Blu-ray: titles are playlists, numbered as on the disc (PLAYLIST/00800.mpls is --title 800)
build/dvdtool scan /Volumes/MY_BLURAY --all            # --all also lists the playlists that were hidden, and why
build/dvdtool rip film.iso --title 800 --profile bd-mkv-copy --audio 0,1 --subs 0 --out ~/Movies
build/dvdtool rip BDMV_folder --title 800 --profile bd-mkv-h264-hw --plex "Jericho" --year 2006 --out /Volumes/Media
build/dvdtool rip film.iso --title 800 --keydb ~/keys/KEYDB.cfg --profile bd-mkv-copy   # AACS-encrypted: your key file
build/dvdtool libs                                     # libdvdread / libdvdcss / libaacs and a KEYDB.cfg found?
build/dvdtool rip /Volumes/MY_DISC --title 1 --skip 10  # a damaged DVD: leave out up to 10 unreadable sectors, list them
build/dvdtool hold /Volumes/MY_DISC 15                 # diagnostic: load, idle 15 s, read again, idle 15 s (watch with lsof -p PID
                                                       # that the drive is let go while idle)
```

Ctrl-C cancels cleanly and removes the partial file.

## How it is built

```
Sources/DVDKit       the engine
  IFOParser            reads VIDEO_TS.IFO / VTS_nn_0.IFO: titles, chapters, cells, audio tracks
  TitleReader          streams a title's sectors into ffmpeg; seeks by presentation time; spots scrambled data
  DVDReadLibrary       loads libdvdread/libdvdcss at run time to read protected discs; lets go of the drive when idle
  Ripper               probe, preview frames, rip, merge, black-bar detection
  SubtitleExtractor    pulls DVD subtitles out of the stream as VobSub, for muxing into MKV
  BluRayParser         reads the playlists (MPLS) and clip info (CLPI, with the keyframe map): titles, chapters, tracks
  BluRayReader         plays a playlist's clips into ffmpeg: keyframe seeking, one time line across clips, decryption
  AACSLibrary          loads libaacs at run time, finds KEYDB.cfg, explains what is missing
  CommandBuilder       ffmpeg arguments and filter graphs
  Encoding, Profiles   formats, settings, edit options, the format list
  PlexNaming           Movies/Title (Year)/Title (Year).ext rules
  DiscCopier           DVD and Blu-ray folder copy and ISO image
Sources/DVDRipper    the SwiftUI app (main window, editor, settings)
Sources/dvdtool      command-line front end
Tools                build script, icon generator, test-disc generators, Blu-ray tests
```

### Testing a Blu-ray without a real disc

`Tools/make_test_bd.py` writes a small, unprotected Blu-ray folder: four 1080p23.976 H.264 clips in `.m2ts` files (192-byte
source packets, PAT/PMT/PCR, keyframe map), seven playlists (a feature of three clips joined seamlessly and with a 3 s
jump, with four chapters and a link point; an extra; a duplicate, a loop and a half-second playlist that must be hidden; a
multi-angle item; a playlist whose time stamps jump backwards), three audio tracks (AC-3 5.1, AC-3 stereo, LPCM) and two
hand-made PGS subtitle tracks. Every frame carries its number as a barcode and every second of film time a beep, so
`Tools/measure_rip.py` can read back, from a ripped file, which frames it holds and when, whether the sound stays with the
picture, when the subtitles appear (and that they draw), and what the chapters are. `Tools/test_bluray.py` runs the lot:

```bash
swift build                                  # or Tools/build_app.sh
python3 -I Tools/test_bluray.py              # about two minutes; exit status 0 when everything passed
python3 -I Tools/make_test_bd.py /tmp/TESTBD && build/dvdtool scan /tmp/TESTBD --all
```

It also rips a synthetic DVD with simulated unreadable sectors (`DVDRIPPER_FAKE_BAD_SECTORS`), against a clean rip
of the same title. It covers scanning and the hidden-playlist rules, full rips in Original and encoded formats, trims inside and across the
joins, a backward time-stamp jump, the multi-angle item, merging, hardware encoding, crop detection, ISO images (and that they
are detached again), folder and ISO copies, 300 extra playlists, the app model through `DVDRIPPER_OPEN` and friends
(languages, trim, Plex naming, the speed readout), and the AACS paths. The test run for the version in this repository:
all checks passed.

For AACS there are no keys and no real library. `Tools/aacs_stub.c` is a stand-in for libaacs that "decrypts" a trivial
XOR pattern (`make_test_bd.py --fake-aacs` marks units as encrypted and applies it). It tests the plumbing: that encrypted
units are recognised, the library and key file are found and passed on, units are decrypted one by one and checked, a
selection of the title is found when the key depends on it, a wrong key is refused, and that each way of failing gets
its message. `--uhd` and `--bdplus` make discs that must be recognised and declined.

**What this does not show.** The playlist, clip-info and index files are written from the Blu-ray format as documented by
libbluray's parsers and public notes, by the same hand as the parser that reads them, so the tests show the app agrees
with that reading of the format, not that it has met every real disc (odd authoring, hundreds of obfuscated playlists,
sub-paths, unusual stream layouts). Real AACS discs and keys, a Blu-ray drive and the quality of real 1080p film encodes
were not available. If libaacs is installed, `Tools/test_bluray.py` also runs the checks against the real library that are
possible without a real disc (see *Encrypted Blu-rays*); decryption is only ever tested through the stand-in. `build/dvdtool scan` works on any Blu-ray, encrypted or not, since playlists and clip
info are not encrypted: running it on a real disc and sending me an odd result is the best next test.

### Testing a DVD without a real disc

`Tools/make_test_dvd.py` writes a small, unprotected DVD-Video folder (two titles, PAL 16:9 and NTSC 4:3,
chapters, two audio tracks and, in title 1, two subtitle tracks, a running clock in the picture). It has `--long`, `--letterbox` and `--scrambled`
variants (`--scrambled` only sets the flag bits; it is plain video, not real CSS):

```bash
python3 -I Tools/make_test_dvd.py /tmp/TESTDISC
build/dvdtool scan /tmp/TESTDISC
```

The app can be driven without clicking through environment variables, for example
`DVDRIPPER_OPEN=/tmp/TESTDISC DVDRIPPER_RIP=1 DVDRIPPER_ALL=1 build/DVD\ Ripper.app/Contents/MacOS/DVDRipper`
(see `TestHooks` in `DVDRipperApp.swift` for the others). `DVDRIPPER_FORCE_LIBRARY=1` sends any disc through
libdvdread, to test that path on an unprotected one.

The DVD structure files in that generator are written from the DVD-Video specification, so the tests show the
app agrees with the format, not that it has met every real disc. Discs with unusual layouts (multi-angle,
several program chains per title, damaged IFO files) are the most likely place for surprises.
