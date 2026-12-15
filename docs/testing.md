# Testing

[← Documentation index](README.md)

There is no real disc in the test suite. The project generates small synthetic discs and measures what comes out of them, so
the whole pipeline can be checked on any Mac with ffmpeg.

```bash
swift build                                  # or Tools/build_app.sh
python3 -I Tools/test_bluray.py              # about two minutes; exit status 0 when everything passed
```

`Tools/test_bluray.py` accepts `--tool PATH/dvdtool` and `--app PATH/DVDRipper` if the binaries are not in the usual places,
and `--keep` to keep its working files.

## What the suite covers

It scans, rips and measures:

- scanning, and the rules that hide duplicate, looping and very short Blu-ray playlists;
- full rips in Original and encoded formats, with trims inside and across clip joins, a backward time-stamp jump, a multi-angle
  item, merging, hardware encoding and crop detection;
- ISO images (and that they are detached again afterwards), folder copies and ISO copies;
- 300 extra playlists;
- the app model through the `DVDRIPPER_*` environment variables (languages, trim, Plex naming, the speed readout);
- the AACS code paths, and a synthetic DVD with simulated unreadable sectors (`DVDRIPPER_FAKE_BAD_SECTORS`) compared with a
  clean rip of the same title.

If libaacs is installed, it also runs the checks against the real library that are possible without a real disc.

Every output is **measured**, not just checked for existence. `Tools/measure_rip.py` reads back, from a ripped file, which frames
it holds and when (each frame carries its number as a barcode), whether the sound stays with the picture (a beep every second of
film time), when the subtitles appear and that they draw, and what the chapters are.

## Test discs

### Blu-ray: `Tools/make_test_bd.py`

Writes a small, unprotected Blu-ray folder:

- four 1080p23.976 H.264 clips in `.m2ts` files (192-byte source packets, PAT/PMT/PCR, keyframe map);
- seven playlists: a feature of three clips joined seamlessly and with a 3 s jump, with four chapters and a link point; an
  extra; a duplicate, a loop and a half-second playlist that must be hidden; a multi-angle item; and a playlist whose time
  stamps jump backwards;
- three audio tracks (AC-3 5.1, AC-3 stereo, LPCM) and two hand-made PGS subtitle tracks.

```bash
python3 -I Tools/make_test_bd.py /tmp/TESTBD && build/dvdtool scan /tmp/TESTBD --all
```

For AACS there are no keys and no real library in the tests. `Tools/aacs_stub.c` is a stand-in for libaacs that "decrypts" a
trivial XOR pattern (`make_test_bd.py --fake-aacs` marks units as encrypted and applies it). It tests the plumbing: that encrypted
units are recognised, that the library and key file are found and passed on, that units are decrypted one by one and checked, that
a selection of the title is found when the key depends on it, that a wrong key is refused, and that each way of failing gets its
message. `--uhd` and `--bdplus` make discs that must be recognised and declined.

### DVD: `Tools/make_test_dvd.py`

Writes a small, unprotected DVD-Video folder: two titles (PAL 16:9 and NTSC 4:3), chapters, two audio tracks and, in title 1, two
subtitle tracks, with a running clock in the picture.

```bash
python3 -I Tools/make_test_dvd.py /tmp/TESTDISC
build/dvdtool scan /tmp/TESTDISC
```

| Option | Effect |
| --- | --- |
| `--long` | Title 1 runs 150 s (for testing cancel and progress) |
| `--letterbox` | Both titles get 80-row black bars above and below the picture |
| `--gaps` | Hides junk sectors between video blocks, which the navigation pointers skip, like the deliberately unreadable stretches some discs have |
| `--scrambled` | Sets the scrambling flag bits of some sectors so the copy-protection check can be tested (plain video, not real CSS) |

## Driving the app without clicking

The app can be driven through environment variables, for scripted tests and screenshots. (Environment variables rather than
arguments, because AppKit treats extra arguments as files to open.) For example:

```bash
DVDRIPPER_OPEN=/tmp/TESTDISC DVDRIPPER_RIP=1 DVDRIPPER_ALL=1 "build/DVD Ripper.app/Contents/MacOS/DVDRipper"
```

| Variable | Effect |
| --- | --- |
| `DVDRIPPER_OPEN=<path>` | Load a disc, folder or ISO at launch |
| `DVDRIPPER_SHEET=edit\|settings` | Open that sheet once the disc has loaded |
| `DVDRIPPER_RIP=1` | Rip the selected titles, print a report, quit |
| `DVDRIPPER_RIP_DELAY=<s>` | Wait that long after loading before the rip starts, so previews are being made when it does |
| `DVDRIPPER_ALL=1`, `DVDRIPPER_TITLE=<n>`, `DVDRIPPER_MERGE=1` | Select all titles, one title, or merge them |
| `DVDRIPPER_PROFILE=<id>`, `DVDRIPPER_CRF=<n>`, `DVDRIPPER_OUT=<folder>` | Format (see `dvdtool profiles`), quality, output folder |
| `DVDRIPPER_PLEX_TITLE=<title>`, `DVDRIPPER_PLEX_YEAR=<year>` | Turn on Plex naming |
| `DVDRIPPER_AUDIO_LANGS=da,en`, `DVDRIPPER_SUB_LANGS=en` | Languages to keep (two-letter codes) |
| `DVDRIPPER_START=<s>`, `DVDRIPPER_END=<s>` | Trim the first selected title |
| `DVDRIPPER_KEYDB=<file>`, `DVDRIPPER_AACS_LIBRARY=<dylib>` | Point Blu-ray decryption at a test key file and library (read by DVDKit; the tests use a stand-in library, never real keys) |
| `DVDRIPPER_SKIP=<n>` | How many unreadable sectors a rip may leave out |
| `DVDRIPPER_FAKE_BAD_SECTORS=1:700,1:701` | Make those sectors (title set:sector) unreadable through libdvdread |
| `DVDRIPPER_FAKE_SLOW_READ=1:300:25` | Make the first read of sector 300 (title set 1) take 25 s, like a drive retrying a damaged spot |
| `DVDRIPPER_EJECT=1` | Let a scripted rip eject the disc when finished, as the app does (use with `DVDRIPPER_STAY=1`) |
| `DVDRIPPER_STAY=1` | Keep the app open after a scripted rip |
| `DVDRIPPER_SHOW_FAILURE=1` | Open the explanation of a failed title (for screenshots) |
| `DVDRIPPER_FORCE_LIBRARY=1` | Send any disc through libdvdread |
| `DVDRIPPER_DEBUG=1` | Print copy-protection decisions and each stage as `[stage] …` |

`TestHooks` in [`Sources/DVDRipper/DVDRipperApp.swift`](../Sources/DVDRipper/DVDRipperApp.swift) is the authoritative list.

## What the tests do not show

The DVD and Blu-ray structure files in the generators are written from the DVD-Video specification and from the Blu-ray format as
documented by libbluray's parsers and public notes, by the same hand as the parsers that read them. The tests therefore show that
the app agrees with that reading of the formats, not that it has met every real disc. Discs with unusual layouts are the most
likely place for surprises: multi-angle, several program chains per title, damaged IFO files, odd authoring, hundreds of
obfuscated playlists, sub-paths, unusual stream layouts.

Real AACS discs and keys, a Blu-ray drive, and the quality of real 1080p film encodes were not available to the tests, and
decryption is only ever tested through the stand-in library.

`build/dvdtool scan` works on any Blu-ray, encrypted or not, since playlists and clip info are not encrypted. Running it on a real
disc and reporting an odd result is the most useful extra test anyone can add.
