# Contributing

Thanks for your interest in DVD Ripper. Bug reports, reports of discs that behave oddly, documentation fixes and pull requests
are all welcome.

## Ground rules

- **No decryption code and no keys.** DVD Ripper loads VideoLAN's libdvdread, libdvdcss and libaacs at run time and never
  bundles, downloads or ships keys. Pull requests that add decryption code or keys, and issues that ask where to find keys or
  `KEYDB.cfg` files, will be closed.
- **Use discs you own.** Do not attach copyrighted material, disc images or key files to issues or pull requests.
- **Real discs are the most valuable test.** `dvdtool scan` works on any Blu-ray, encrypted or not, and on any DVD folder. If a
  disc scans oddly, an issue with its output is a great contribution.

## Development setup

You need macOS 13 or later, Swift 5.9 or later (Xcode or the Command Line Tools) and ffmpeg:

```bash
brew install ffmpeg
swift build                          # debug build of the library, the app and dvdtool
Tools/build_app.sh                   # app bundle at build/DVD Ripper.app and build/dvdtool
```

Run the end-to-end suite before you open a pull request:

```bash
python3 -I Tools/test_bluray.py      # about two minutes; exit status 0 when everything passed
```

It uses generated discs only. See [docs/testing.md](docs/testing.md) for what it covers and how to drive the app from scripts.

## Code

- The engine lives in `Sources/DVDKit`; the app (`Sources/DVDRipper`) and the command line (`Sources/dvdtool`) are thin front ends.
  Put disc and ffmpeg logic in `DVDKit`. [docs/architecture.md](docs/architecture.md) is a map.
- Follow the style of the surrounding code. Comments explain *why*, especially around drives, discs and ffmpeg quirks.
- The build should stay free of warnings.
- Add a check to `Tools/test_bluray.py` for behaviour that can be measured on a generated disc.

## Pull requests

1. Fork, and branch from `main`.
2. Keep each pull request to one change, and describe what changed and why.
3. Make sure `swift build` is clean and the end-to-end suite passes.
4. Update the documentation under `docs/` and the [changelog](CHANGELOG.md) when behaviour changes.

## Reporting a bug

Use the issue form and include your macOS version, the kind of disc (DVD, Blu-ray, ISO), the output of `build/dvdtool libs`, and
the failure details that the app copies with **Copy details**. See [docs/troubleshooting.md](docs/troubleshooting.md).
