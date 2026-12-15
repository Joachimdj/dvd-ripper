# Blu-ray

[← Documentation index](README.md)

Blu-ray discs, Blu-ray folders (a folder that contains `BDMV`, or `BDMV` itself) and Blu-ray ISO images load the same way as
DVDs and work the same way: title list, audio and subtitle languages, MKV or MP4 output, trims and edits, Plex naming, merge,
speed readout. Encrypted discs need libaacs and your own key file; see [Copy-protected discs](copy-protection.md).

## What differs from DVDs

- **Titles are playlists** (`BDMV/PLAYLIST/*.mpls`), listed as "Playlist 00800" with duration, chapters, picture size and the
  number of clips. Duplicates (the same clips), loops (the same stretch twice) and anything under a second are hidden;
  `dvdtool scan --all` lists them with the reason. Some discs ship hundreds of look-alike playlists to hinder copying. All of
  those are listed, the film is usually the longest, and the thumbnails help. Picking the right one automatically is not solved.
- **Sound** is AC-3, E-AC-3, DTS, DTS-HD, TrueHD or LPCM, and each track is labelled with its language. The *Original* format
  keeps every track as it is (LPCM becomes FLAC, because Matroska has no tag for Blu-ray LPCM). The encoding formats keep the
  channel layout (AC-3 surround, 640 kbit/s) instead of downmixing to stereo. A disc does not say which track is a commentary,
  so none is marked.
- **Subtitles** are PGS pictures. They are copied into the MKV as they are, with their language, so they stay selectable in
  Plex. There is no OCR, and a disc does not mark its forced tracks in the playlist, so none is flagged forced.
- **Formats.** With a Blu-ray loaded the *Blu-ray* group is listed first and chosen the first time:
  - *MKV · Original, no re-encode*: picture, sound and subtitles exactly as on the disc, as fast as the disk reads;
  - H.264 and H.265 at 1080p with software or hardware (VideoToolbox) encoding;
  - MP4 H.264;
  - folder and ISO copies of discs that are not encrypted.

  DVD and Blu-ray remember their own last format.
- **Trims in Original mode** start at the first keyframe after the time you set (up to a second or two later), as for DVDs.
  Every encoding format cuts at the frame. Chapters, trims, crop, colour, watermark and snapshots work as for DVDs.
- **Multi-angle** items play angle 1. Playlists that join several clips are played as one stream: the clips' time stamps are
  joined into one time line, sound and subtitles are cut at the item boundaries, and a seamless join stays seamless. Merging two
  Blu-ray titles into one file assumes they have the same streams.
- **Damaged discs.** Blu-ray discs are not read with the skip-and-continue behaviour used for DVDs: an unreadable file stops
  the rip.

## Speed and size

1080p is about five times the picture of a DVD and takes far longer to encode. The footer shows the real speed ("2.1× real
time") and the time left, measured over the last 20 seconds.

- Hardware encoding is several times faster than software at the price of larger files for the same quality. Hardware bitrates
  follow the picture size (about 11 Mbit/s for H.264 or 7.5 Mbit/s for H.265 at 1080p).
- *Original* is as big as the film on the disc, typically 20 to 40 GB.

Measured on an Apple M3 Max with a synthetic 1080p test disc, 110 s of picture:

| Format | Time | Speed |
| --- | --- | --- |
| Original (no re-encode) | 0.5 s | over 200× real time (about 490 MB/s off the SSD) |
| Hardware H.264 | 7.4 s | about 15× |
| Hardware H.265 | 7.6 s | about 15× |
| Software H.264 (x264, medium, CRF 19) | 30 s | about 3.6× |

The test picture is a clean pattern and far easier to encode than film, and a real disc is read from an optical drive at a
fraction of the SSD's speed. Expect real discs to be slower, software encoding most of all (possibly around real time). The
footer's readout shows the real figure.

## Not supported

Java menus and BD-J extras, text subtitles, 3D, Ultra HD Blu-ray (AACS 2.0) and BD+.
