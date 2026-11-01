#!/usr/bin/env python3
"""Builds a small, unprotected DVD-Video folder for testing DVD Ripper without a real disc.

    python3 -I Tools/make_test_dvd.py OUTPUT_DIR [--scrambled] [--long] [--letterbox] [--gaps]

Title 1: PAL 720x576, 16:9, 21 s, three cells / three chapters, two AC-3 tracks (en 440 Hz, da 880 Hz),
         two subtitle tracks (en: white bar at the bottom, 3 s to 5 s; da, flagged "forced": red bar at the top,
         8 s to 10 s), VOB data split over two files.
Title 2: NTSC 720x480, 4:3, 9 s, one cell, one AC-3 track (en 660 Hz).
The video shows a running clock so trims and seeks can be checked by eye.
With --long, title 1 runs 150 s (for testing cancel and progress).
With --letterbox, both titles have 80-row black bars above and below the picture.
Every navigation pack carries a real DSI (where its block ends, where the next block starts, the way back). With --gaps, 6
junk sectors (all 0xFF) are hidden before every 7th block, between the blocks and outside them: the navigation pointers
skip them, like the deliberately unreadable stretches some discs have, which a player never reads.
With --scrambled, the scrambling flag of some sectors is set so the copy-protection check can be tested.
The IFO files are written from the DVD-Video spec, so this checks the app against the format, not a real disc.
"""
import os
import shutil
import struct
import subprocess
import sys
import tempfile


def bcd(n):
    return ((n // 10) << 4) | (n % 10)


def dvd_time(seconds, pal):
    whole = int(seconds)
    fps = 25 if pal else 30
    frames = int(round((seconds - whole) * fps))
    code = 1 if pal else 3
    return bytes([bcd(whole // 3600), bcd(whole // 60 % 60), bcd(whole % 60), (code << 6) | bcd(frames)])


def video_pts(sectors, index):
    """Presentation time (s) of the first video picture at or after sector `index`."""
    for s in sectors[index:]:
        if s[17] in range(0xE0, 0xF0) and s[21] & 0x80:
            b = s[23:28]
            return (((b[0] >> 1) & 7) << 30 | b[1] << 22 | (b[2] >> 1) << 15 | b[3] << 7 | b[4] >> 1) / 90000.0
    raise ValueError("no video PTS")


def make_vob(path, pal, wide, seconds, tones, letterbox=False):
    size = "720x576" if pal else "720x480"
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
           "-f", "lavfi", "-i", f"testsrc=size={size}:rate={25 if pal else 30000/1001}:duration={seconds}"]
    for hz in tones:
        cmd += ["-f", "lavfi", "-i", f"sine=frequency={hz}:sample_rate=48000:duration={seconds}"]
    cmd += ["-map", "0:v"] + sum((["-map", f"{i + 1}:a"] for i in range(len(tones))), [])
    if letterbox:  # 80 black rows above and below the picture
        cmd += ["-vf", f"scale=720:{416 if pal else 320},pad=720:{576 if pal else 480}:0:80:black"]
    cmd += ["-c:v", "mpeg2video", "-aspect", "16:9" if wide else "4:3", "-target", "pal-dvd" if pal else "ntsc-dvd",
            "-c:a", "ac3", "-b:a", "192k", "-ac", "2", path]
    subprocess.run(cmd, check=True)
    data = open(path, "rb").read()
    assert len(data) % 2048 == 0
    return [data[i:i + 2048] for i in range(0, len(data), 2048)]


def pts_bytes(pts):
    return bytes([0x21 | ((pts >> 29) & 0x0E), (pts >> 22) & 0xFF, ((pts >> 14) & 0xFE) | 1, (pts >> 7) & 0xFF, ((pts << 1) & 0xFE) | 1])


def make_spu(x1, y1, w, h, colour, seconds):
    """A real DVD subpicture unit: a solid bar of palette entry `colour`, shown for `seconds`."""
    line = bytes([0x00, 0x01])                      # run of pixel value 1 to the end of the line
    top, bottom = line * ((h + 1) // 2), line * (h // 2)
    top_off, bottom_off = 4, 4 + len(top)
    dcsq1 = bottom_off + len(bottom)
    x2, y2 = x1 + w - 1, y1 + h - 1
    cmds1 = (bytes([0x03, 0x00, colour << 4])        # palette: pattern colour
             + bytes([0x04, 0xFF, 0xF0])             # contrast: pattern opaque, background clear
             + bytes([0x05, x1 >> 4, ((x1 & 0xF) << 4) | (x2 >> 8), x2 & 0xFF, y1 >> 4, ((y1 & 0xF) << 4) | (y2 >> 8), y2 & 0xFF])
             + bytes([0x06, top_off >> 8, top_off & 0xFF, bottom_off >> 8, bottom_off & 0xFF])
             + bytes([0x01, 0xFF]))                  # start display, end
    dcsq2 = dcsq1 + 4 + len(cmds1)
    delay = round(seconds * 90000 / 1024)
    seq1 = struct.pack(">HH", 0, dcsq2) + cmds1
    seq2 = struct.pack(">HH", delay, dcsq2) + bytes([0x02, 0xFF])   # stop display; next points at itself
    body = top + bottom + seq1 + seq2
    return struct.pack(">HH", 4 + len(body), dcsq1) + body


def subtitle_sector(pack_header, substream, spu, pts):
    pes_len = 3 + 5 + 1 + len(spu)
    pes = b"\x00\x00\x01\xbd" + struct.pack(">H", pes_len) + b"\x81\x80\x05" + pts_bytes(pts) + bytes([substream]) + spu
    body = pack_header + pes
    pad = 2048 - len(body)
    return body + b"\x00\x00\x01\xbe" + struct.pack(">H", pad - 6) + b"\xff" * (pad - 6)


def add_subtitles(sectors):
    """Inserts the test subtitles into the VOB sectors at the right time positions."""
    base = int(video_pts(sectors, 0) * 90000)
    plans = [(0x20, 3.0, make_spu(80, 480, 300, 40, 1, 2.0)),    # en: white, bottom left
             (0x21, 8.0, make_spu(80, 60, 300, 40, 2, 2.0))]     # da: red, top left
    for substream, at, spu in sorted(plans, key=lambda p: -p[1]):
        target = base + int((at - 0.3) * 90000)                  # a little before it is shown
        index = next(i for i, sec in enumerate(sectors)
                     if sec[17] in range(0xE0, 0xF0) and sec[21] & 0x80 and video_pts_at(sec) >= target)
        sectors.insert(index, subtitle_sector(sectors[index][:14], substream, spu, base + int(at * 90000)))
    return sectors


def video_pts_at(sector):
    b = sector[23:28]
    return ((b[0] >> 1) & 7) << 30 | b[1] << 22 | (b[2] >> 1) << 15 | b[3] << 7 | b[4] >> 1


def is_nav(sector):
    return sector[17] == 0xBB and sector[38:42] == b"\x00\x00\x01\xbf"


def add_navigation(sectors, gaps=False):
    """Fills the DSI of every navigation pack: `vobu_ea` (where its block ends, relative to the pack), `next_vobu` and `prev_vobu`
    (30-bit distances to the neighbouring nav packs, 0x3FFFFFFF for none). With `gaps`, junk sectors are put before every
    7th block; the pointers lead over them."""
    out, junk, navs = [], set(), []
    for s in sectors:
        if is_nav(s):
            if gaps and navs and len(navs) % 7 == 0:
                for _ in range(6):
                    junk.add(len(out))
                    out.append(b"\xff" * 2048)
            navs.append(len(out))
        out.append(s)
    for n, idx in enumerate(navs):
        nxt = navs[n + 1] if n + 1 < len(navs) else None
        end = (nxt if nxt is not None else len(out)) - 1
        while end in junk:
            end -= 1
        data = bytearray(out[idx])
        assert data[1024:1028] == b"\x00\x00\x01\xbf", "unexpected nav pack layout"
        struct.pack_into(">I", data, 1031 + 8, end - idx)
        struct.pack_into(">I", data, 1031 + 314, 0x3FFFFFFF if nxt is None else 0x80000000 | (nxt - idx))
        struct.pack_into(">I", data, 1031 + 318, 0x3FFFFFFF if n == 0 else 0x80000000 | (idx - navs[n - 1]))
        out[idx] = bytes(data)
    return out


def pad(b):
    return bytes(b) + b"\x00" * (-len(b) % 2048)


def vts_ifo(pal, wide, langs, cells, seconds, subs=()):
    """cells: list of (first_sector, last_vobu_start, last_sector, duration)."""
    mat = bytearray(2048)
    mat[0:12] = b"DVDVIDEO-VTS"
    mat[0x21] = 0x11
    struct.pack_into(">I", mat, 0xC8, 1)  # VTS_PTT_SRPT at sector 1
    struct.pack_into(">I", mat, 0xCC, 2)  # VTS_PGCIT at sector 2
    mat[0x200] = (1 << 6) | ((1 if pal else 0) << 4) | ((3 if wide else 0) << 2)
    mat[0x203] = len(langs)
    for i, lang in enumerate(langs):
        o = 0x204 + 8 * i
        mat[o] = 0x04          # AC-3, language present
        mat[o + 1] = 0x01      # 2 channels
        mat[o + 2:o + 4] = lang.encode()
        mat[o + 5] = 1         # code extension: normal
    mat[0x255] = len(subs)
    for i, (lang, _, extension) in enumerate(subs):
        o = 0x256 + 6 * i
        mat[o] = 0x01          # language present
        mat[o + 2:o + 4] = lang.encode()
        mat[o + 5] = extension   # 1 normal, 9 forced

    ptt = bytearray(struct.pack(">HHI", 1, 0, 0))
    ptt += struct.pack(">I", 12)
    for n in range(len(cells)):
        ptt += struct.pack(">HH", 1, n + 1)
    struct.pack_into(">I", ptt, 4, len(ptt) - 1)

    pgc = bytearray(0xEC)
    pgc[2] = len(cells)
    pgc[3] = len(cells)
    pgc[4:8] = dvd_time(seconds, pal)
    for i in range(len(langs)):
        struct.pack_into(">H", pgc, 0x0C + 2 * i, 0x8000 | (i << 8))
    for i, (_, number, _) in enumerate(subs):
        struct.pack_into(">I", pgc, 0x1C + 4 * i, 0x80000000 | number << 24 | number << 16 | number << 8 | number)
    for i, ycrcb in enumerate([0x00108080, 0x00EB8080, 0x0052F05A]):   # black, white, red
        struct.pack_into(">I", pgc, 0xA4 + 4 * i, ycrcb)
    programs = bytes(range(1, len(cells) + 1))
    programs += b"\x00" * (len(programs) % 2)
    playback = b"".join(
        b"\x00\x00\x00\x00" + dvd_time(d, pal) + struct.pack(">IIII", first, 0, last_start, last)
        for first, last_start, last, d in cells)
    position = b"".join(struct.pack(">HBB", 1, 0, n + 1) for n in range(len(cells)))
    struct.pack_into(">H", pgc, 0xE6, 0xEC)
    struct.pack_into(">H", pgc, 0xE8, 0xEC + len(programs))
    struct.pack_into(">H", pgc, 0xEA, 0xEC + len(programs) + len(playback))
    pgc += programs + playback + position

    pgcit = bytearray(struct.pack(">HHI", 1, 0, 0))
    pgcit += struct.pack(">II", 0x81000000, 16)
    pgcit += pgc
    struct.pack_into(">I", pgcit, 4, len(pgcit) - 1)
    return pad(mat) + pad(ptt) + pad(pgcit)


def vmg_ifo(titles):
    mat = bytearray(2048)
    mat[0:12] = b"DVDVIDEO-VMG"
    mat[0x21] = 0x11
    struct.pack_into(">H", mat, 0x3E, len(titles))
    struct.pack_into(">I", mat, 0xC4, 1)
    table = bytearray(struct.pack(">HHI", len(titles), 0, 8 + 12 * len(titles) - 1))
    for vts, chapters in titles:
        table += struct.pack(">BBHHBBI", 0x3C, 1, chapters, 0, vts, 1, 0)
    return pad(mat) + pad(table)


def build(out, scrambled=False, long=False, letterbox=False, gaps=False):
    video_ts = os.path.join(out, "VIDEO_TS")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(video_ts)
    os.makedirs(os.path.join(out, "AUDIO_TS"))
    work = tempfile.mkdtemp()
    titles = []

    specs = [  # pal, wide, seconds, tones, langs, cells
        (True, True, 150 if long else 21, [440, 880], ["en", "da"], 3),
        (False, False, 9, [660], ["en"], 1),
    ]
    for vts, (pal, wide, seconds, tones, langs, cell_count) in enumerate(specs, start=1):
        sectors = make_vob(os.path.join(work, f"t{vts}.vob"), pal, wide, seconds, tones, letterbox)
        if vts == 1:
            sectors = add_subtitles(sectors)
        sectors = add_navigation(sectors, gaps)
        navs = [i for i, s in enumerate(sectors) if is_nav(s)]
        # Cells start at navigation packs, as on a real disc.
        starts = [0] + [min(navs, key=lambda n: abs(n - len(sectors) * k / cell_count)) for k in range(1, cell_count)]
        ends = [s - 1 for s in starts[1:]] + [len(sectors) - 1]
        cells = []
        for k, (first, last) in enumerate(zip(starts, ends)):
            # Cell lengths are presentation times, as on a real disc.
            end_time = video_pts(sectors, ends[k] + 1) if k + 1 < cell_count else video_pts(sectors, 0) + seconds
            duration = end_time - video_pts(sectors, first)
            last_start = max(n for n in navs if n <= last)
            cells.append((first, last_start, last, duration))
        total = sum(c[3] for c in cells)

        if scrambled and vts == 2:
            for i in range(10, len(sectors), 40):
                s = bytearray(sectors[i])
                if s[17] != 0xBB:
                    s[0x14] |= 0x30
                    sectors[i] = bytes(s)

        if vts == 1:  # split across two files, like a title over 1 GB
            half = len(sectors) // 2
            parts = [sectors[:half], sectors[half:]]
        else:
            parts = [sectors]
        for n, part in enumerate(parts, start=1):
            with open(os.path.join(video_ts, f"VTS_{vts:02d}_{n}.VOB"), "wb") as f:
                f.write(b"".join(part))
        subs = [("en", 0, 1), ("da", 1, 9)] if vts == 1 else []
        ifo = vts_ifo(pal, wide, langs, cells, total, subs)
        for ext in ("IFO", "BUP"):
            with open(os.path.join(video_ts, f"VTS_{vts:02d}_0.{ext}"), "wb") as f:
                f.write(ifo)
        titles.append((vts, cell_count))

    ifo = vmg_ifo(titles)
    for ext in ("IFO", "BUP"):
        with open(os.path.join(video_ts, f"VIDEO_TS.{ext}"), "wb") as f:
            f.write(ifo)
    shutil.rmtree(work)
    print(f"wrote {out}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    build(sys.argv[1], scrambled="--scrambled" in sys.argv, long="--long" in sys.argv, letterbox="--letterbox" in sys.argv, gaps="--gaps" in sys.argv)
