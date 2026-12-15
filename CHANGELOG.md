# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- When a DVD has more unreadable sectors than the limit allows, a rip that had already reached at least 30 seconds and 5 % of
  the film is kept as `Title - incomplete.mkv`, marked *Incomplete* in the app, instead of being thrown away.
- A **stage box** that shows which step loading, ripping and ejecting has reached, with the time each step took.
- A banner that explains when macOS denies access to the disc, and loads the disc when access is granted.
- The disc is ejected after a rip that finished without a failure (switchable under *Preferences ▸ After a rip*).
- `dvdtool help`, with every command and option.

### Changed

- Preview pictures are cut off when a rip starts, so they no longer share the drive's speed with the rip.
- `dvdtool` reports an unknown command by name and points to `dvdtool help`.
- Documentation reorganised: a short README, with the detail in [`docs/`](docs/README.md).
- Added an MIT license, contribution guidelines and continuous integration.

## [1.0] - 2026-11-01

Initial version: a native macOS app and the `dvdtool` command line for ripping DVDs and Blu-rays, folders and ISO images, with
Blu-ray playlists, libdvdread/libdvdcss and libaacs support, Plex naming, editing and damaged-disc handling.
