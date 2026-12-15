# Feature reference

[← Documentation index](README.md)

| Area | What is supported |
| --- | --- |
| **Input** | DVD discs, `VIDEO_TS` folders and ISO images; Blu-ray discs, `BDMV` folders and ISO images |
| **Copy-protected discs** | CSS-scrambled DVDs through libdvdread and libdvdcss; AACS-encrypted Blu-rays through libaacs and your own `KEYDB.cfg` (see [Copy-protected discs](copy-protection.md)) |
| **Title list** | Selection with thumbnails, durations, chapters, aspect ratio, PAL/NTSC |
| **Video formats** | MOV, MP4, AVI, FLV, MKV, WebM, MPEG, WMV, 3GP, VOB, DivX, ASF. MP4 and MKV are also available as H.265, and MKV as a fast copy without re-encoding |
| **Audio formats** | MP3, WAV, OGG, M4A, WMA, AC3, FLAC |
| **Device presets** | iPhone, iPad, iPod, Apple TV, Galaxy Tab, Surface, Nexus, HTC, Lumia, Xoom and more, as H.264/AAC profiles with sensible level and size caps |
| **Disc copies** | UDF ISO image or plain copy of `VIDEO_TS`; for Blu-ray a copy of `BDMV` (unencrypted discs only) |
| **Trim** | Accurate to about a frame |
| **Merge** | Titles joined in order; other titles are letterboxed to the first one's size |
| **Crop** | Manual, with black-bar detection |
| **Watermark** | Text or image, with position, opacity and size |
| **Colour and picture** | Brightness, contrast, saturation, hue, rotation, de-interlacing |
| **Encoding settings** | Bitrate, resolution, encoder, frame rate, aspect ratio; audio encoder, bitrate, sample rate, channels |
| **Hardware encoding** | Optional VideoToolbox encoding for H.264 and H.265 |
| **Snapshots** | BMP, JPG, GIF and PNG |
| **Compare** | Side-by-side frame preview of source and output (not a video player) |
| **Audio tracks** | Several tracks per file, with languages |
| **Subtitles** | Picture subtitles in MKV: VobSub from a DVD, PGS from a Blu-ray |
| **Chapters** | Kept in MP4, MKV, MOV, WebM and M4A |
| **Plex** | Movie folder and file naming, extras, versions (see [Using the app](using-the-app.md#naming-files-for-plex)) |
| **Damaged discs** | Skips a limited number of unreadable sectors, keeps a partial rip, reports drive stalls (see [Damaged and unreadable discs](damaged-discs.md)) |

## Not included

- Text subtitles (disc subtitles are pictures, and there is no OCR)
- A built-in video player
- Multi-angle selection (angle 1 is used)
- Blu-ray menus and BD-J extras
- Ultra HD Blu-ray and BD+ discs
- Automatic updates
