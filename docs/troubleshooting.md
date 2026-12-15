# Troubleshooting

[← Documentation index](README.md)

## The disc does not show up, or a red "macOS is not letting DVD Ripper read …" banner appears

The permission for removable volumes was refused or never answered. The dialog can be hidden behind other windows.

- Answer **Allow**, or switch on **Removable Volumes** for DVD Ripper under *System Settings ▸ Privacy & Security ▸ Files &
  Folders*. The disc then loads by itself when you return to the app.
- If DVD Ripper is not in that list, reset the question and open the app again:

  ```bash
  tccutil reset SystemPolicyRemovableVolumes local.dvdripper.app
  ```

- Builds signed with an ad-hoc signature are a new app to macOS after every rebuild, so macOS asks again. Sign with a
  certificate to keep the answer (see [Building from source](../README.md#building-from-source)).

The command-line `dvdtool` is not affected: it runs with the permissions of the Terminal it is started from.

## A DVD will not unlock

- Check that the libraries are installed and found: `build/dvdtool libs`.
- Run the app from Terminal with `DVDRIPPER_DEBUG=1` to see which copy-protection test failed and why.
- Press **Check again** in the banner after installing the libraries.

Details are in [Copy-protected discs](copy-protection.md#diagnosing-a-disc-that-will-not-unlock).

## A Blu-ray will not unlock

The banner says what is missing: the libaacs library, the key file, or a key for this disc. The disc's ID is shown in the form
`KEYDB.cfg` files use. See [Copy-protected discs](copy-protection.md#blu-rays-aacs). Ultra HD Blu-rays and discs with BD+ are
not supported.

## ffmpeg not found

DVD Ripper needs `ffmpeg` and `ffprobe`:

```bash
brew install ffmpeg
```

Your ffmpeg does not need Blu-ray support: DVD Ripper reads the disc itself and gives ffmpeg a plain stream.

## A rip failed

Click the red **Failed ⓘ** mark, or **Why?** in the summary line. The panel explains what happened and what to try, and
**Copy details** copies the technical details for a bug report. Failures are also logged to
`~/Library/Logs/DVD Ripper/failures.log`. See [Damaged and unreadable discs](damaged-discs.md#when-a-rip-fails).

## The drive seems stuck

A drive retrying a damaged spot can be silent for minutes. The app says so and pauses previews on that disc. See
[Damaged and unreadable discs](damaged-discs.md#when-the-drive-stalls).

## Reporting a problem

Please [open an issue](https://github.com/Joachimdj/dvd-ripper/issues/new/choose) with your macOS version, the kind of disc
(DVD, Blu-ray, ISO), the output of `build/dvdtool libs`, and the copied failure details. Do not attach keys or `KEYDB.cfg`
files.
