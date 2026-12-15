# DVD Ripper

**Rip DVDs and Blu-rays on your Mac to MKV, MP4 and more, with a native app or from the command line.**

[![CI](https://github.com/Joachimdj/dvd-ripper/actions/workflows/ci.yml/badge.svg)](https://github.com/Joachimdj/dvd-ripper/actions/workflows/ci.yml)
![Platform](https://img.shields.io/badge/macOS-13%2B-blue)
![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Load a disc, tick the titles, pick a format, press **Rip Selected**. DVD Ripper is a native SwiftUI app that reads DVD-Video and
Blu-ray discs, disc folders and ISO images with its own parsers, and hands the picture and sound to your installed
[ffmpeg](https://ffmpeg.org) for conversion.

<p align="center">
  <img src="docs/images/main-window.png" alt="DVD Ripper main window with a loaded disc" width="48%">
  <img src="docs/images/edit-sheet.png" alt="The Edit sheet: original and output preview, trim, crop, effects and watermark" width="48%">
</p>
<p align="center"><sub>Screenshots show a generated sample disc (<code>Tools/make_test_dvd.py</code>), not a commercial title.</sub></p>

## Features

- **DVD and Blu-ray**: discs, `VIDEO_TS` / `BDMV` folders and ISO images. Titles are listed with thumbnails, duration, chapters,
  aspect ratio and PAL/NTSC; on a Blu-ray the titles are playlists.
- **Many outputs**: MKV, MP4 (H.264 and H.265), MOV, AVI, WebM, FLV, MPEG, WMV, 3GP, VOB, DivX and ASF; MP3, WAV, OGG, M4A, WMA,
  AC3 and FLAC for audio only; device presets; and a fast **MKV copy without re-encoding**. Optional VideoToolbox hardware
  encoding.
- **Tracks and languages**: keep several audio tracks and picture subtitles (VobSub, PGS) with their languages. Chapters are kept.
- **Editing**: trim, crop (with black-bar detection), brightness, contrast, saturation, hue, rotation, de-interlacing, text or
  image watermark, snapshots, and merging titles.
- **Plex-ready naming**: `Movies/Title (Year)/Title (Year).mkv`, extras, and versions that never overwrite each other.
- **Protected discs, without bundled decryption**: uses VideoLAN's libdvdread, libdvdcss and libaacs when you have installed
  them, and your own `KEYDB.cfg` for Blu-ray. No keys are included or downloaded. See [Copy-protected discs](docs/copy-protection.md).
- **Damaged discs**: skips a limited number of unreadable sectors, saves what was read if a disc gives up part-way, and says
  plainly when the drive is retrying. See [Damaged and unreadable discs](docs/damaged-discs.md).
- **`dvdtool`**: the same engine on the command line, for scripting.

## Getting started

### Requirements

- macOS 13 or later
- Swift 5.9 or later (Xcode or the Command Line Tools)
- [ffmpeg](https://ffmpeg.org) (your ffmpeg does not need Blu-ray support: DVD Ripper reads the disc and gives ffmpeg a plain stream)

### Build and run

```bash
git clone https://github.com/Joachimdj/dvd-ripper.git
cd dvd-ripper
brew install ffmpeg
Tools/build_app.sh                 # builds build/DVD Ripper.app and build/dvdtool (about two minutes the first time)
open "build/DVD Ripper.app"
```

Only if you want to open **copy-protected** discs, and where the law allows it (see the [legal notice](#legal-notice)):

```bash
brew install libdvdread libdvdcss      # CSS-scrambled DVDs
brew install libaacs                   # AACS-encrypted Blu-rays; you supply your own KEYDB.cfg
```

The app finds these libraries at run time, so there is nothing to configure.

### Building from source

`Tools/build_app.sh` signs the app with the first Apple Development or Developer ID certificate in your keychain, or with the
identity in `CODESIGN_IDENTITY` (`CODESIGN_IDENTITY=-` signs ad hoc). macOS asks once for access to removable volumes the first
time you load a physical disc and remembers the answer for as long as the signature stays the same. With an ad-hoc signature
every rebuild is a new app to macOS, which asks again. `Tools/build_app.sh debug` makes a debug build, and plain `swift build`
builds the packages without making an app bundle.

If a disc does not show up, see [Troubleshooting](docs/troubleshooting.md).

## Command line

```bash
build/dvdtool scan /Volumes/MY_DISC                                   # titles, chapters, audio and subtitle tracks
build/dvdtool rip /Volumes/MY_DISC --title 1 --profile mp4-h264 --out ~/Movies
build/dvdtool rip movie.iso --title 1 --plex "Jericho" --year 2006 --out /Volumes/Media   # Plex layout
build/dvdtool rip film.iso --title 800 --profile bd-mkv-copy --out ~/Movies               # Blu-ray, no re-encode
build/dvdtool help                                                    # every command and option
```

See the [command-line reference](docs/command-line.md).

## Documentation

| Guide | Contents |
| --- | --- |
| [Using the app](docs/using-the-app.md) | Ripping step by step, the stage box, ejecting, languages, Plex naming |
| [Feature reference](docs/features.md) | Formats, edits, presets and what is not included |
| [Command line](docs/command-line.md) | `dvdtool` commands, options and examples |
| [Blu-ray](docs/blu-ray.md) | Playlists, tracks, formats, speed, limits |
| [Copy-protected discs](docs/copy-protection.md) | CSS and AACS: libraries, key file, what was and was not verified |
| [Damaged and unreadable discs](docs/damaged-discs.md) | Skipping sectors, partial rips, drive stalls, failure reports |
| [Troubleshooting](docs/troubleshooting.md) | Disc not showing up, unlocking problems, reporting an issue |
| [Architecture](docs/architecture.md) | How the code is organised |
| [Testing](docs/testing.md) | Synthetic test discs, the end-to-end suite, driving the app from scripts |

## Project layout

```
Sources/DVDKit       the engine: disc parsers, readers, ripper, ffmpeg command building
Sources/DVDRipper    the SwiftUI app
Sources/dvdtool      the command-line front end
Tools                build script, icon generator, test-disc generators and end-to-end tests
docs                 documentation
```

## Testing

There is no real disc in the test suite. It generates synthetic DVD and Blu-ray discs, rips them, and measures the output frame by
frame and beep by beep:

```bash
swift build
python3 -I Tools/test_bluray.py        # about two minutes; needs ffmpeg
```

See [Testing](docs/testing.md) for what is covered and, just as important, what is not.

## Contributing

Bug reports, odd discs and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first. Contributions that add
decryption code or keys cannot be accepted.

## Legal notice

DVD Ripper is meant for making personal copies of discs you own, such as moving a film to your own media server. It contains no
decryption code and no keys, and it does not download any. Protected discs are read through third-party libraries that you
install yourself.

Laws on circumventing copy protection differ between countries, and in some it is not permitted even for private copies. You are
responsible for checking the rules where you live. The authors do not give legal advice and accept no responsibility for how this
software is used.

Plex, Blu-ray and other product names are trademarks of their owners; this project is not affiliated with or endorsed by them.

## License

[MIT](LICENSE) © Joachim Dittmann

## Acknowledgements

[FFmpeg](https://ffmpeg.org) does all the encoding. [libdvdread, libdvdcss](https://www.videolan.org/developers/libdvdcss.html)
and [libaacs](https://www.videolan.org/developers/libaacs.html) are VideoLAN projects, loaded at run time. libdvdread's description
of the DVD navigation data and the notes and parsers of libbluray were the references for the format code.
