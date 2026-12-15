# Architecture

[← Documentation index](README.md)

DVD Ripper reads the disc itself, with its own DVD-Video and Blu-ray parsers, and hands only a plain stream to ffmpeg. All disc
reading happens in `DVDKit`; ffmpeg only ever sees a pipe. That is why the installed ffmpeg does not need Blu-ray or CSS
support.

```
Package.swift           three targets: DVDKit (library), DVDRipper (app), dvdtool (CLI)

Sources/DVDKit          the engine
  IFOParser               reads VIDEO_TS.IFO / VTS_nn_0.IFO: titles, chapters, cells, audio tracks
  NavPack                 DVD navigation packs: where each video block ends and the next begins
  TitleReader             streams a title's sectors into ffmpeg; seeks by presentation time; spots scrambled data
  DVDReadLibrary          loads libdvdread/libdvdcss at run time to read protected discs; lets go of the drive when idle
  BluRayParser            reads playlists (MPLS) and clip info (CLPI, with the keyframe map): titles, chapters, tracks
  BluRayReader            plays a playlist's clips into ffmpeg: keyframe seeking, one time line across clips, decryption
  AACSLibrary             loads libaacs at run time, finds KEYDB.cfg, explains what is missing
  DiscSource              finds DVDs and Blu-rays (mounted discs, VIDEO_TS / BDMV folders, ISO images)
  DVDModel, BluRayModel   the model of discs, titles, tracks, errors (with advice) and rip results
  Ripper                  probe, preview frames, rip, merge, black-bar detection
  SubtitleExtractor       pulls DVD subtitles out of the stream as VobSub, for muxing into MKV
  CommandBuilder          ffmpeg arguments and filter graphs
  FFmpegRunner            locates and runs ffmpeg and ffprobe; cancellation
  Encoding, Profiles      formats, settings, edit options, the format list
  PlexNaming              Movies/Title (Year)/Title (Year).ext rules
  Watermark               renders text watermarks to an image, since ffmpeg has no text filter here
  DiscCopier              DVD and Blu-ray folder copy and ISO image

Sources/DVDRipper       the SwiftUI app
  DVDRipperApp            entry point, menu commands, environment-variable test hooks
  AppModel                app state and the rip workflow
  ContentView             main window: title list, language bar, footer, stage box, protection banner
  EditSheet               trim, crop, colour, watermark, snapshots
  SettingsSheet           encoder and quality settings, and the preferences window
  FailureView             the explanation panel for a failed rip, and the failure log

Sources/dvdtool         command-line front end (see command-line.md)

Tools                   build script, icon generator, test-disc generators and tests (see testing.md)
```

## Design notes

- **Run-time loading of protection libraries.** `DVDReadLibrary` and `AACSLibrary` load libdvdread, libdvdcss and libaacs with
  `dlopen` when they are present. Nothing is linked or bundled, so the app builds and runs without them, and unprotected discs
  never touch them.
- **One reader at a time.** A drive answers one request at a time, so the app serialises disc reads and cuts off previews when a
  rip starts. See [Damaged and unreadable discs](damaged-discs.md).
- **Verification instead of trust.** Data that comes out of a decryption library is checked to be valid video before it is used
  (by counting MPEG start codes on a DVD, and unit by unit on a Blu-ray), so a wrong key cannot silently produce a damaged file.
- **Drive etiquette.** The drive is released after a few idle seconds so macOS can eject the disc, and reopened by the next read.
