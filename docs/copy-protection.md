# Copy-protected discs

[← Documentation index](README.md)

> **Legal notice.** Laws on circumventing copy protection differ between countries, and in some it is not permitted even
> for private copies. Do not use any of what is described on this page where it is prohibited. You are responsible for
> checking the rules where you live and for using DVD Ripper only with discs you own. See also the
> [disclaimer in the README](../README.md#legal-notice).

DVD Ripper contains **no decryption code and no keys of its own**. It works without any of the libraries described below, and
unprotected discs never use them. For a protected disc it can load open-source libraries from VideoLAN, which you install
yourself, at run time. If they are not installed, a protected disc is reported as such and ripping is disabled.

| Disc | Protection | Libraries | You also need |
| --- | --- | --- | --- |
| DVD | CSS | `libdvdread`, `libdvdcss` | nothing else |
| Blu-ray | AACS | `libaacs` | a `KEYDB.cfg` that you supply |
| Ultra HD Blu-ray | AACS 2.0 | — | not supported |
| Blu-ray with BD+ | BD+ | — | not supported |

## DVDs (CSS)

```bash
brew install libdvdread libdvdcss
```

The app finds the libraries at run time, so there is nothing to configure. When a disc is scrambled and the libraries are
present, the header shows **Unlocked with libdvdcss** and everything works as on any other disc: ripping, previews, ISO and
folder copies. If the libraries are missing, or the disc still cannot be unlocked, a banner says so and the Rip button stays
disabled. **Check again** re-reads the disc after you install them.

### How the app checks that unlocking worked

The app checks that what comes back looks like real video, so a wrong key cannot silently produce a damaged rip. The check
counts MPEG start codes: wrongly unscrambled data has almost none, while real video at a high bitrate has them in only a
minority of sectors. (An earlier version required most sectors to contain one and refused a genuine disc whose unscrambled
data had 13 %.)

The check reads only sectors that the film itself plays: four places spread over the cells of the longest title in each title
set. It does not read the start of a VOB file, menus or padding. Some discs make those unreadable on purpose, and a drive
spends minutes retrying each such sector, during which the disc cannot be ejected.

A sector that cannot be read when the disc is first checked does not make the disc "copy-protected". Through libdvdread that
means damage, so the rip decides what to do (see [Damaged and unreadable discs](damaged-discs.md)). Only a disc where
*nothing* can be read, or whose data comes out scrambled, is reported as locked.

### Diagnosing a disc that will not unlock

Run the app from Terminal once to see what it decided. It says which test failed and why, for example
`through libdvdread: 134 video sectors in the sample, only 18 hold a start code`:

```bash
DVDRIPPER_DEBUG=1 "build/DVD Ripper.app/Contents/MacOS/DVDRipper"
build/dvdtool libs                 # are the libraries found?
```

`DVDRIPPER_FORCE_LIBRARY=1` sends any disc through libdvdread, which is useful for testing that path on an unprotected disc.

## Blu-rays (AACS)

Nearly all commercial Blu-rays are encrypted with AACS. DVD Ripper uses the open-source **libaacs** library, found at run time
like libdvdread, together with a key file, `KEYDB.cfg`, **that you supply**. The app does not download, bundle or invent keys.

```bash
brew install libaacs     # libaacs 0.12.0 from Homebrew core, with libgcrypt, libgpg-error and json-c; about 7 MB
```

Put your `KEYDB.cfg` at `~/Library/Preferences/aacs/KEYDB.cfg` (where libaacs itself looks on macOS;
`/Library/Preferences/aacs/` and `~/.config/aacs/` work too), or choose it in the app (*Choose KEYDB.cfg…* in the banner or in
Preferences) or with `dvdtool --keydb`.

With the library and a key for the disc, the header shows **Unlocked with libaacs** and ripping works as on any other disc.
Every decrypted unit is checked to be valid video data, so a wrong key can never produce a damaged rip. Otherwise a banner says
what is missing (the library, the key file, or a key for this disc, with the disc's ID in the form `KEYDB.cfg` files use) and
the Rip button stays disabled. `build/dvdtool libs` shows what was found.

**Ultra HD Blu-rays** (AACS 2.0) and discs with **BD+** are recognised and declined with a message: DVD Ripper cannot decrypt
the first and cannot undo the second (a copy would have damaged pictures).

Folder and ISO copies are for discs that are not encrypted. An encrypted disc is decrypted on the way to an MKV, but a copy of
its files would still be encrypted.

### What has and has not been verified

**Checked against the real libaacs.** libaacs 0.12.0's header and exported symbols were compared with the code that loads it:
the calls (`aacs_init` and `aacs_open_device`, with `aacs_open2` as the fallback for older versions; `aacs_decrypt_unit`,
`aacs_select_title`, `aacs_close`, `aacs_error_str`), the error codes (-1 to -10, including "unsupported AACS version" for
Ultra HD) and where it looks for `KEYDB.cfg` on macOS. A disc with placeholder AACS files is rejected by the real library as
"Corrupt disc" and shown as such. Testing against it also showed two behaviours that are now handled: the library opens a disc
even when it holds no key for it and only the first decryption fails (so "no key file" and "no key for this disc" are told apart
after that), and it writes its log to stderr (now quiet unless `DVDRIPPER_DEBUG` is set; its own `AACS_DEBUG_MASK` is left alone).

**Not yet verified.** The key lookup and the decryption with the real library, which need a real disc, keys and a Blu-ray
drive. A stand-in library tests the rest of the plumbing (see [Testing](testing.md)). Likewise, the unlocking of a scrambled DVD
is done by libdvdcss and has not been tried against a real scrambled disc by the project's own tests; everything around it is
tested. Whether a particular USB drive reads Blu-ray at all is up to the disc and drive, and a disc that macOS cannot mount
cannot be loaded: copy it to a folder or image with another tool first.
