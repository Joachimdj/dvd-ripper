# Damaged and unreadable discs

[← Documentation index](README.md)

Optical drives handle a damaged spot by retrying for minutes. This page describes what DVD Ripper does about that, and how it
tells you.

## Damaged DVDs

If the drive cannot read part of the film (a dirty or scratched disc, or a stretch made unreadable on purpose), it retries for
minutes (about three on the drive this was developed with) and then gives up on that sector. By default a rip may then leave
out up to **10** unreadable sectors and carry on. The limit is set under *Preferences ▸ Damaged DVDs*, or with
`dvdtool rip … --skip N`. A limit of 0 stops at the first one, with "The drive could not read sector N of title set M".

- Only the sectors the drive fails on are left out (one 2 KB pack each, so a short glitch in picture or sound). The stretch is
  re-read sector by sector, and the next few thousand sectors in small pieces, since damage comes in patches. A sector that
  failed once is not asked for again.
- A hole in the sound is filled with silence, so the sound after it stays in step with the picture (verified against a clean
  rip).
- More than the limit stops the reading, with the reason. A rip that had reached at least 30 seconds and 5 % of the film does
  not throw that away: ffmpeg is given the end of its input and finishes a proper file from what was read, which is saved as
  `Title - incomplete.mkv` (with Plex naming, `Movie (Year) - incomplete.mkv`, another version of the movie). The title is
  marked orange *Incomplete*, an alert says how far the file reaches (its own measured length) and what to do (clean the disc
  and rip again, set the end of the title before the damage under *Edit*, or raise the limit), and the disc is left in the
  drive. A rip that stops sooner than that fails and leaves no file.
- At the end the rip says where each gap happened: an alert in the app (and an orange "Done, with gaps" mark on the title) and
  a `WARNING` line on the command line. Places are given as times in the finished file ("about 0:19 (sector 1500)"). The time
  is an estimate, spread evenly over the cell the sector is in, and was within a second of the real place in testing.
- Each skipped sector costs the drive its minutes of retrying, so a badly damaged disc takes very long; the limit bounds that.
  Cancelling waits for the drive's current attempt to end. Previews and thumbnails never skip.

## Gaps between video blocks

A DVD's film is a chain of video blocks (VOBUs, about half a second each), and the navigation pack that opens each block says
where the block ends and where the next one begins. A player follows those pointers. Some discs hide stretches of deliberately
unreadable sectors *between* blocks, where a player never looks but a program that reads straight through the file runs into
them.

DVD Ripper handles this without any setting. When a read fails, the stretch is re-read sector by sector, and a sector that lies
between two blocks by the pointers (checked: the next block's back pointer must lead back) is not damage. The reader goes on at
the next block and from then on follows the pointers, so it never asks the drive for a gap again. At the end the summary says
how many such sectors were passed over ("not part of the film"). A sector *inside* a block is damage, handled as described above.
If the pointers do not check out, the reader falls back to reading in sequence.

`dvdtool navwalk <disc> [--title N] [--steps K]` shows what a disc's pointers say: block sizes, gaps, and whether the back
pointers agree. The layout of the navigation data (DSI offsets) follows libdvdread's description and has been tested on
synthetic discs only.

## When the drive stalls

A drive that retries a damaged spot does not answer for minutes, and the app reads the disc one request at a time, so
everything else waits behind it, including a rip that has just been started. Instead of a silent "Starting…", the app says
what is happening, under the disc's name or in the footer: *"The drive has been retrying one read for 2 min 10 s, probably at a
damaged spot…"*.

- After 15 seconds of this the app also stops making preview pictures on that disc ("Previews paused"), since each one is a
  read at an arbitrary place. It never makes previews while a rip is starting.
- A preview that is still being made when the rip starts is cut off at once. The drive reads one thing at a time, and a
  preview that carried on took half of a rip's speed for the first minutes (0.6× real time instead of 1.7× in measurements).
  Missing pictures are made after the rip.
- The wait itself cannot be shortened or cancelled, because the request is inside the drive. Cancel still stops the rip.
- The preview and trim seek gives up at the first unreadable spot and reads from the start of the cell instead of probing a
  dozen more.

`DVDRIPPER_RIP_DELAY=<seconds>` starts a scripted rip that long after the disc has loaded, to test this.

## When a rip fails

A title that could not be ripped shows a red **Failed ⓘ** mark. Clicking it opens an explanation: *what happened* in plain
words, *what to try*, the format and settings in use, and, for ffmpeg errors, the technical details, with **Copy details** to
paste into a bug report. After a rip with a failure the summary line also has a **Why?** button that opens the same panel.

Every failure is also appended to `~/Library/Logs/DVD Ripper/failures.log` (**Show log** in the panel). The command line prints
the same *What to try* list under its error. Scripted test runs write no log.
