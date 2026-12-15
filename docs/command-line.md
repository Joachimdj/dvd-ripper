# Command line: `dvdtool`

[← Documentation index](README.md)

`dvdtool` is a command-line front end to the same engine (`DVDKit`) that the app uses. It is handy for scripting and for
testing without the GUI. [`Tools/build_app.sh`](../Tools/build_app.sh) puts it at `build/dvdtool`; `swift build` puts it at
`.build/debug/dvdtool`.

```bash
dvdtool help            # every command and option
```

`<disc>` can be a mounted disc (`/Volumes/MY_DISC`), a `VIDEO_TS` or `BDMV` folder (or the folder that holds one), or an ISO
image.

## Commands

| Command | Purpose |
| --- | --- |
| `scan <disc> [--all]` | List titles (Blu-ray: playlists) with chapters, audio and subtitle tracks. `--all` also lists the Blu-ray playlists that were hidden, and why |
| `rip <disc> [options]` | Rip a title, or merge several, to a file |
| `crop <disc> [--title N] [--at SECONDS]` | Detect black bars |
| `profiles` | List the output format ids for `--profile` |
| `libs` | Show whether libdvdread, libdvdcss, libaacs and a `KEYDB.cfg` were found |
| `navwalk`, `sectormap`, `hold` | Diagnostics, described under [Damaged and unreadable discs](damaged-discs.md) and below |

## `rip` options

| Option | Meaning |
| --- | --- |
| `--title N` | Title to rip (default: the longest). On a Blu-ray, titles are numbered as the playlists are: `PLAYLIST/00800.mpls` is `--title 800` |
| `--profile ID` | Output format (default `mp4-h264`; see `dvdtool profiles`) |
| `--out DIR` | Output folder (default: the current folder) |
| `--start S`, `--end S` | Trim to this stretch, in seconds |
| `--crop L,T,R,B` | Crop margins, in pixels |
| `--watermark TEXT` | Burn in a text watermark |
| `--brightness B` | Brightness, from -1 to 1 |
| `--rotate DEGREES` | Rotate by 90, 180 or 270 degrees |
| `--crf N`, `--height N`, `--fps N` | Override the profile's quality, maximum height and frame rate |
| `--hw` | Use hardware (VideoToolbox) encoding |
| `--audio 0,1`, `--subs 0,2` | Tracks to keep, by position in `scan` (the first is 0). Subtitles need MKV |
| `--merge 1,2,3` | Join these titles, in order, into one file |
| `--plex TITLE [--year Y] [--extra]` | Name and place the file for Plex; `--extra` files it under `Other` |
| `--skip N` | DVD: leave out up to N unreadable sectors instead of stopping |
| `--keydb PATH` | Blu-ray: the `KEYDB.cfg` for AACS-encrypted discs (you supply it) |

Ctrl-C cancels cleanly and removes the partial file.

## Examples

```bash
# Look at a disc
dvdtool scan /Volumes/MY_DISC                      # titles, chapters, audio and subtitle tracks (also a Blu-ray)
dvdtool profiles                                   # output format ids

# DVD
dvdtool rip /Volumes/MY_DISC --title 1 --profile mp4-h264 --out ~/Movies
dvdtool rip movie.iso --title 2 --start 60 --end 300 --crop 0,60,0,60 --watermark "My clip"
dvdtool rip movie.iso --merge 1,2 --profile mkv-h264
dvdtool rip movie.iso --title 1 --profile mkv-h264 --audio 0,1 --subs 0,2        # tracks by position in `scan`
dvdtool rip movie.iso --title 1 --plex "Jericho" --year 2006 --out /Volumes/Media  # Plex layout
dvdtool crop movie.iso --title 1 --at 300          # detect black bars
dvdtool rip /Volumes/MY_DISC --title 1 --skip 10   # a damaged DVD: leave out up to 10 unreadable sectors, and list them

# Blu-ray: titles are playlists, numbered as on the disc
dvdtool scan /Volumes/MY_BLURAY --all              # --all also lists the playlists that were hidden, and why
dvdtool rip film.iso --title 800 --profile bd-mkv-copy --audio 0,1 --subs 0 --out ~/Movies
dvdtool rip BDMV_folder --title 800 --profile bd-mkv-h264-hw --plex "Jericho" --year 2006 --out /Volumes/Media
dvdtool rip film.iso --title 800 --keydb ~/keys/KEYDB.cfg --profile bd-mkv-copy   # AACS-encrypted: your own key file

# Environment
dvdtool libs                                       # libdvdread / libdvdcss / libaacs and a KEYDB.cfg found?
```

## Diagnostics

| Command | Purpose |
| --- | --- |
| `navwalk <disc> [--title N] [--cell C] [--steps K] [--sequential --until SECTOR]` | Follow the video blocks' navigation pointers and show block sizes, gaps and whether the back pointers agree |
| `sectormap <disc> [--title N] --from SECTOR --to SECTOR` | Show what each sector of a range is. Reads them all, so keep the range to places known to be readable |
| `hold <disc> [SECONDS]` | Load a disc like the app, idle, read again, idle. While it runs, `lsof -p <pid>` shows that the drive is let go while idle |
