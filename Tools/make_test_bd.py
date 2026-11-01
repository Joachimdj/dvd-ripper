#!/usr/bin/env python3
"""Builds a small, unprotected Blu-ray folder (BDMV) for testing DVD Ripper without a real disc.

    python3 -I Tools/make_test_bd.py OUTPUT_DIR [--long] [--fake-aacs] [--uhd] [--bdplus] [--junk N]

Clips (1920x1080, 23.976 fps H.264, m2ts with 192-byte source packets, PAT/PMT/PCR like a disc):
  00000.m2ts  10.01 s, PTS starts at 10 s
  00001.m2ts  8.01 s used out of 10 s (1 s of lead-in and 1 s of lead-out around the playlist item), PTS continues
              exactly where 00000 ends (a "seamless" join)
  00002.m2ts  6.01 s, PTS starts 3 s after 00001's end (a "non-seamless" join with a forward jump)
  00003.m2ts  6.01 s, a separate extra (one audio track, no subtitles)
Every clip has video (PID 0x1011), the audio tracks below and PGS subtitle tracks (0x1200 en, 0x1201 da) where listed:
  0x1100 eng AC-3 5.1 (440 Hz), 0x1101 dan AC-3 stereo (880 Hz), 0x1102 ger LPCM stereo (660 Hz)

Playlists (BDMV/PLAYLIST):
  00000.mpls  the feature: clips 00000 + 00001 (in at the 1 s keyframe, out at 9 s) + 00002, 24.02 s, 4 chapters
              (plus a link point that must not count as a chapter)
  00001.mpls  the extra, clip 00003, 6.01 s, one audio track
  00002.mpls  an exact copy of 00000 (must be hidden as a duplicate)
  00003.mpls  clip 00003 played twice with the same in/out (a loop; must be hidden)
  00004.mpls  half a second of clip 00003 (must be hidden as too short)
  00005.mpls  a multi-angle item (angle 1 = clip 00003 from 1 s to 5 s, angle 2 = clip 00000), 4 s
  00006.mpls  clip 00002 then clip 00000: a backward jump of the time stamps, 16.01 s
  with --junk N: N more playlists of obfuscation-style short fragments (hidden or tiny), for speed tests

The picture carries a 14-bit barcode in the top-left corner: the number of the frame in the film
(0 at the start of the feature; 4000+ for frames that lie outside the playlist items; 6000+ for the extra).
The audio is a tone that beeps for 0.15 s at every whole second of film time. Tools/measure_rip.py reads both.

--fake-aacs marks every aligned unit "encrypted" and scrambles it with a trivial XOR pattern that only the test
library Tools/aacs_stub.c undoes. It contains no AACS keys or cryptography; it exists to test the plumbing
(detection, library loading, unit-by-unit decryption, error messages). --uhd sets the index.bdmv version of an
Ultra HD disc and --bdplus adds a BDSVM folder, to test that those are recognised.

The playlist, clip-info and index files are written from the Blu-ray format as documented by libbluray and the
public file-format notes, so this tests the app against that reading of the format, not against a real disc.
"""
import os
import shutil
import struct
import subprocess
import sys
import tempfile

FR = (24000, 1001)
FRAME = FR[1] / FR[0]
W, H = 1920, 1080
VPID = 0x1011
GOP = 24                      # frames per GOP (one keyframe each)
UNIT = 6144                   # an aligned unit: 32 source packets of 192 bytes
PGS_EN, PGS_DA = 0x1200, 0x1201
AUDIO = [  # pid, language, codec, channels, tone
    (0x1100, "eng", "ac3", 6, 440),
    (0x1101, "dan", "ac3", 2, 880),
    (0x1102, "ger", "lpcm", 2, 660),
]


# ---------------------------------------------------------------- clips

def barcode_value(spec):
    """ffmpeg expression for the number shown in the barcode for frame `n` of a clip."""
    p, f, s = spec["preroll"], spec["frames"], spec["start"]
    return f"if(lt(n,{p}),{spec['outside']}+n,if(lt(n,{p + f}),{s}+n-{p},{spec['outside']}+n))"


def video_filter(spec):
    value = barcode_value(spec)
    parts = ["drawbox=x=0:y=0:w=600:h=56:color=black:t=fill"]
    for k in range(14):
        parts.append(f"drawbox=x={k * 40}:y=0:w=40:h=56:color=white:t=fill:"
                     f"enable='gte(mod(floor(({value})/pow(2,{k})),2),1)'")
    return ",".join(parts)


def pgs_segment(kind, pts, dts, payload):
    return b"PG" + struct.pack(">II", pts & 0xFFFFFFFF, dts & 0xFFFFFFFF) + bytes([kind]) + struct.pack(">H", len(payload)) + payload


def pgs_clear(t, number, x, y, bw=400, bh=60):
    """A display set that removes whatever is shown."""
    pcs = struct.pack(">HHBHBBBB", W, H, 0x10, number, 0x00, 0, 0, 0)
    wds = bytes([1]) + struct.pack(">BHHHH", 0, x, y, bw, bh)
    return pgs_segment(0x16, t, t, pcs) + pgs_segment(0x17, t, t, wds) + pgs_segment(0x80, t, t, b"")


def pgs_events(events):
    """events: (start s, end s, x, y, (Y, Cr, Cb)) -> bytes of a .sup file: a clear display set at 0 (ffmpeg moves every
    input's first time stamp to zero, so the file must start there), then a show and a clear display set per event."""
    out = pgs_clear(0, 0, events[0][2], events[0][3])
    number = 1
    for start, end, x, y, (yy, cr, cb) in events:
        bw, bh = 400, 60
        t = round(start * 90000)
        rle = b"".join(bytes([0, 0xC0 | (bw >> 8), bw & 0xFF, 1, 0, 0]) for _ in range(bh))   # a run of colour 1, then end of line
        pcs = struct.pack(">HHBHBBBB", W, H, 0x10, number, 0x80, 0, 0, 1) + struct.pack(">HBBHH", 0, 0, 0, x, y)
        wds = bytes([1]) + struct.pack(">BHHHH", 0, x, y, bw, bh)
        pds = bytes([0, 0]) + bytes([0, 16, 128, 128, 0]) + bytes([1, yy, cr, cb, 255])
        ods = struct.pack(">HBB", 0, 0, 0xC0) + (len(rle) + 4).to_bytes(3, "big") + struct.pack(">HH", bw, bh) + rle
        d = t - 4500
        out += (pgs_segment(0x16, t, d, pcs) + pgs_segment(0x17, t, d, wds) + pgs_segment(0x14, t, d, pds)
                + pgs_segment(0x15, t, d, ods) + pgs_segment(0x80, t, d, b""))
        number += 1
        out += pgs_clear(round(end * 90000), number, x, y)
        number += 1
    return out


WHITE, RED = (235, 128, 128), (82, 240, 90)


def make_clip(work, path, spec):
    total = spec["preroll"] + spec["frames"] + spec["postroll"]
    seconds = total * FRAME
    c = (spec["start"] - spec["preroll"]) * FRAME if spec["kind"] == "main" else 0.0
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
           "-f", "lavfi", "-i", f"testsrc2=size={W}x{H}:rate={FR[0]}/{FR[1]}:duration={seconds:.6f}"]
    for pid, lang, codec, channels, tone in spec["audio"]:
        gate = f"lt(mod(t+{c:.6f},1),0.15)"
        cmd += ["-f", "lavfi", "-i", f"aevalsrc=exprs='0.6*sin(2*PI*{tone}*t)*{gate}':s=48000:d={seconds:.6f}"]
    maps = ["-map", "0:v"] + sum((["-map", f"{i + 1}:a"] for i in range(len(spec["audio"]))), [])
    sub_inputs = []
    for n, (pid, events) in enumerate(spec["subs"]):
        sup = os.path.join(work, f"sub{n}-{os.path.basename(path)}.sup")
        open(sup, "wb").write(pgs_events(events))
        cmd += ["-f", "sup", "-i", sup]
        maps += ["-map", f"{1 + len(spec['audio']) + n}:s"]
        sub_inputs.append(pid)
    cmd += maps
    cmd += ["-vf", video_filter(spec), "-c:v", "libx264", "-preset", "ultrafast", "-crf", "20", "-g", str(GOP),
            "-keyint_min", str(GOP), "-sc_threshold", "0", "-bf", "2", "-pix_fmt", "yuv420p",
            "-x264-params", "open-gop=0:aud=1"]
    for n, (pid, lang, codec, channels, tone) in enumerate(spec["audio"]):
        if codec == "ac3":
            cmd += [f"-c:a:{n}", "ac3", f"-ac:a:{n}", str(channels), f"-b:a:{n}", "448k" if channels > 2 else "192k"]
        else:
            cmd += [f"-c:a:{n}", "pcm_bluray", f"-ac:a:{n}", str(channels), f"-ar:a:{n}", "48000"]
    if sub_inputs:
        cmd += ["-c:s", "copy"]
    pids = [VPID] + [a[0] for a in spec["audio"]] + sub_inputs
    for n, pid in enumerate(pids):
        cmd += [f"-streamid", f"{n}:{pid}"]
    cmd += ["-f", "mpegts", "-mpegts_m2ts_mode", "1", "-mpegts_copyts", "1", "-mpegts_pmt_start_pid", "0x100",
            "-mpegts_service_id", "1", "-pes_payload_size", "0", "-muxrate", "18000000", "-output_ts_offset", f"{spec['offset']:.6f}", path]
    subprocess.run(cmd, check=True)


# ---------------------------------------------------------------- m2ts analysis

def pes_pts(b):
    return ((b[0] >> 1) & 7) << 30 | b[1] << 22 | (b[2] >> 1) << 15 | b[3] << 7 | b[4] >> 1


def analyse(path):
    """Keyframe positions of the video stream: [(source packet number, pts at 90 kHz)] and the last picture's pts."""
    data = open(path, "rb").read()
    count = len(data) // 192
    keys, pictures = [], []
    for i in range(count):
        o = i * 192 + 4
        assert data[o] == 0x47, "lost sync at packet %d" % i
        pid = ((data[o + 1] & 0x1F) << 8) | data[o + 2]
        pusi = data[o + 1] & 0x40
        afc = (data[o + 3] >> 4) & 3
        p = o + 4
        rai = False
        if afc & 2:
            length = data[p]
            if length > 0:
                rai = bool(data[p + 1] & 0x40)
            p += 1 + length
        if pid == VPID and pusi and (afc & 1) and data[p:p + 3] == b"\x00\x00\x01" and data[p + 7] & 0x80:
            pts = pes_pts(data[p + 9:p + 14])
            pictures.append(pts)
            if rai:
                keys.append((i, pts))
    return keys, pictures, count


def pad_to_units(path):
    """Fills the file with null packets (PID 0x1FFF) to a whole number of aligned units, as on a disc."""
    data = bytearray(open(path, "rb").read())
    count = len(data) // 192
    last_ats = struct.unpack(">I", bytes(data[(count - 1) * 192:(count - 1) * 192 + 4]))[0] & 0x3FFFFFFF
    while (len(data) // 192) % 32:
        last_ats = (last_ats + 1000) & 0x3FFFFFFF
        data += struct.pack(">I", last_ats) + bytes([0x47, 0x1F, 0xFF, 0x10]) + b"\xff" * 184
    open(path, "wb").write(data)
    return len(data) // 192


# ---------------------------------------------------------------- CLPI

def clpi(packets, keys, pictures, streams):
    """streams: [(pid, coding type, attribute bytes (4))]. PTS values at 45 kHz."""
    first45 = min(pictures) // 2
    last = max(pictures)
    end45 = (last + round(90000 * FRAME)) // 2
    clip_info = struct.pack(">HBBIII", 0, 1, 1, 0, 3_000_000, packets) + b"\x00" * 128
    clip_info += struct.pack(">HB", 0x001E, 0x80) + b"HDMV" + b"\x00" * 25
    clip_info = struct.pack(">I", len(clip_info)) + clip_info

    seq = struct.pack(">BB", 0, 1) + struct.pack(">IBB", 0, 1, 0) + struct.pack(">HIII", VPID, 0, first45, end45)
    seq = struct.pack(">I", len(seq)) + seq

    prog = struct.pack(">BB", 0, 1) + struct.pack(">IHBB", 0, 0x100, len(streams), 0)
    for pid, coding, attr in streams:
        body = bytes([coding]) + attr
        prog += struct.pack(">HB", pid, len(body)) + body
    prog = struct.pack(">I", len(prog)) + prog

    # EP map: coarse entries group fine entries that share the upper bits of pts and spn.
    fine, coarse = [], []
    for spn, pts90 in keys:
        key = (pts90 >> 20, spn >> 17)
        if not coarse or coarse[-1][0] != key:
            coarse.append((key, len(fine), pts90 >> 19 & 0x3FFF, spn))
        fine.append((1, pts90 >> 9 & 0x7FF, spn & 0x1FFFF))
    coarse_bytes = b"".join(struct.pack(">II", ref << 14 | pts, spn) for _, ref, pts, spn in coarse)
    fine_bytes = b"".join(struct.pack(">I", (angle << 31) | (1 << 28) | (pts << 17) | spn) for angle, pts, spn in fine)
    stream_map = struct.pack(">I", 4 + len(coarse_bytes)) + coarse_bytes + fine_bytes
    # EP map: reserved byte, number of streams, then one 12-byte entry per stream (pid, 10 reserved bits,
    # 4 bits stream type (1 = video), 16 bits coarse count, 18 bits fine count, address of the stream's map,
    # relative to the start of the EP map: 2 + 12).
    packed = (1 << 34) | (len(coarse) << 18) | len(fine)
    cpi_body = (struct.pack(">HBB", 1, 0, 1) + struct.pack(">H", VPID) + packed.to_bytes(6, "big")
                + struct.pack(">I", 2 + 12) + stream_map)
    cpi = struct.pack(">I", len(cpi_body)) + cpi_body

    marks = struct.pack(">I", 0)
    header_len = 40
    seq_at = header_len + len(clip_info)
    prog_at = seq_at + len(seq)
    cpi_at = prog_at + len(prog)
    marks_at = cpi_at + len(cpi)
    header = b"HDMV0200" + struct.pack(">IIIII", seq_at, prog_at, cpi_at, marks_at, 0) + b"\x00" * 12
    return header + clip_info + seq + prog + cpi + marks


def video_attr(): return bytes([(6 << 4) | 1, 3 << 4, 0, 0])      # 1080p, 23.976, 16:9
def audio_attr(channels, lang): return bytes([(6 if channels > 2 else 3) << 4 | 1]) + lang.encode()
def pg_attr(lang): return lang.encode() + b"\x00"


def clip_streams(audio, subs):
    streams = [(VPID, 0x1B, video_attr())]
    for pid, lang, codec, channels, _ in audio:
        streams.append((pid, 0x81 if codec == "ac3" else 0x80, audio_attr(channels, lang)))
    for pid, lang in subs:
        streams.append((pid, 0x90, pg_attr(lang)))
    return streams


# ---------------------------------------------------------------- MPLS

def stn(audio, subs):
    def entry(pid, coding, attr):
        e = bytes([9, 1]) + struct.pack(">H", pid) + b"\x00" * 6
        a = bytes([coding]) + attr
        return e + bytes([len(a)]) + a
    body = entry(VPID, 0x1B, video_attr())
    for pid, lang, codec, channels, _ in audio:
        body += entry(pid, 0x81 if codec == "ac3" else 0x80, audio_attr(channels, lang))
    for pid, lang in subs:
        body += entry(pid, 0x90, pg_attr(lang))
    # reserved, then the counts: video, audio, PG, IG, secondary audio, secondary video, PiP PG, reserved
    content = b"\x00\x00" + bytes([1, len(audio), len(subs), 0, 0, 0, 0]) + b"\x00" * 5 + body
    return struct.pack(">H", len(content)) + content


def play_item(clip, in45, out45, connection, audio, subs, angles=()):
    body = clip.encode() + b"M2TS" + struct.pack(">H", (1 if angles else 0) << 4 | connection) + bytes([0])
    body += struct.pack(">II", in45, out45) + b"\x00" * 8 + bytes([0x80, 0]) + struct.pack(">H", 0)
    if angles:
        body += bytes([1 + len(angles), 0x00])
        for name in angles:
            body += name.encode() + b"M2TS" + bytes([0])
    body += stn(audio, subs)
    return struct.pack(">H", len(body)) + body


def mpls(items, marks):
    """items: bytes of play items; marks: [(type, item id, time45)]."""
    playlist = struct.pack(">HHH", 0, len(items), 0) + b"".join(items)
    playlist = struct.pack(">I", len(playlist)) + playlist
    mark_body = struct.pack(">H", len(marks)) + b"".join(
        struct.pack(">BBHIHI", 0, kind, item, t, 0xFFFF, 0) for kind, item, t in marks)
    mark_section = struct.pack(">I", len(mark_body)) + mark_body
    app_info = struct.pack(">I", 14) + bytes([0, 1]) + struct.pack(">H", 0) + b"\x00" * 8 + b"\x00\x00"
    playlist_at = 40 + len(app_info)
    marks_at = playlist_at + len(playlist)
    return b"MPLS0200" + struct.pack(">III", playlist_at, marks_at, 0) + b"\x00" * 20 + app_info + playlist + mark_section


# ---------------------------------------------------------------- the disc

def index_bdmv(version):
    app = struct.pack(">I", 34) + b"\x00" * 34
    entries = struct.pack(">I", 0x40000000) + struct.pack(">HH", 0, 0) + struct.pack(">I", 0)
    indexes = entries + entries + struct.pack(">H", 1) + entries
    indexes = struct.pack(">I", len(indexes)) + indexes
    return b"INDX" + version.encode() + struct.pack(">II", 40 + len(app), 0) + b"\x00" * 24 + app + indexes


def movie_object():
    return b"MOBJ0200" + struct.pack(">I", 0) + b"\x00" * 28 + struct.pack(">I", 6) + b"\x00" * 2 + struct.pack(">H", 0) + b"\x00\x00"


def xor_key(i): return (i * 37 + 11) & 0xFF


def scramble(path):
    """The fake-AACS test scrambling: sets the encryption flag and XORs bytes 16.. of each unit (undone by Tools/aacs_stub.c)."""
    data = bytearray(open(path, "rb").read())
    for u in range(0, len(data), UNIT):
        data[u] |= 0xC0
        for i in range(16, UNIT):
            data[u + i] ^= xor_key(i)
    open(path, "wb").write(data)


def build(out, long=False, fake_aacs=False, uhd=False, bdplus=False, junk=0):
    shutil.rmtree(out, ignore_errors=True)
    bdmv = os.path.join(out, "BDMV")
    for folder in ("STREAM", "CLIPINF", "PLAYLIST", "BACKUP", os.path.join("META", "DL")):
        os.makedirs(os.path.join(bdmv, folder))
    os.makedirs(os.path.join(out, "CERTIFICATE"))
    work = tempfile.mkdtemp()

    feature_a = 2880 if long else 240
    offset_a = 10.0
    end_a = offset_a + feature_a * FRAME
    offset_b = end_a                                  # seamless: continues exactly
    frames_b = 192
    end_b = offset_b + (24 + frames_b + 24) * FRAME
    offset_c = end_b + 3.0                            # non-seamless: 3 s jump forward
    frames_c = 144
    cut = feature_a + frames_b                        # film frame where clip 2 begins

    en = lambda t: (t[0], t[1], 100, 900, WHITE)
    da = lambda t: (t[0], t[1], 100, 60, RED)
    s = lambda frame: frame * FRAME                    # film time of a frame
    # subtitle events in film time -> clip time is film time minus the film time of the clip's first frame
    def local(events, film_first_frame, maker):
        return [maker((a - s(film_first_frame), b - s(film_first_frame))) for a, b in events]
    en_events = [(3.0, 5.0), (s(feature_a) + 3.0, s(feature_a) + 5.0), (s(cut) + 2.0, s(cut) + 4.0)]
    da_events = [(7.0, 9.0), (s(feature_a) + 5.0, s(feature_a) + 7.0), (s(cut) + 1.0, s(cut) + 1.5)]
    subs = [(PGS_EN, "eng"), (PGS_DA, "dan")]
    all_audio = AUDIO

    first_b = feature_a - GOP                         # film frame at which clip 1's data begins (its lead-in)
    specs = {
        0: dict(kind="main", start=0, frames=feature_a, preroll=0, postroll=GOP, outside=4000, offset=offset_a, audio=all_audio,
                subs=[(PGS_EN, local(en_events[:1], 0, en)), (PGS_DA, local(da_events[:1], 0, da))]),
        1: dict(kind="main", start=feature_a, frames=frames_b, preroll=GOP, postroll=GOP, outside=4000, offset=offset_b,
                audio=all_audio,
                subs=[(PGS_EN, local(en_events[1:2], first_b, en)), (PGS_DA, local(da_events[1:2], first_b, da))]),
        2: dict(kind="main", start=cut, frames=frames_c, preroll=0, postroll=0, outside=4000, offset=offset_c, audio=all_audio,
                subs=[(PGS_EN, local(en_events[2:], cut, en)), (PGS_DA, local(da_events[2:], cut, da))]),
        3: dict(kind="extra", start=0, frames=144, preroll=0, postroll=0, outside=6000, offset=50.0,
                audio=[(0x1100, "eng", "ac3", 2, 330)], subs=[]),
    }
    specs[3]["start"] = 6000                            # the extra's barcode counts from 6000

    info = {}
    for number, spec in specs.items():
        path = os.path.join(bdmv, "STREAM", f"{number:05d}.m2ts")
        make_clip(work, path, spec)
        keys, pictures, count = analyse(path)
        packets = pad_to_units(path)
        streams = clip_streams(spec["audio"], [(pid, "eng" if pid == PGS_EN else "dan") for pid, _ in spec["subs"]])
        data = clpi(packets, keys, pictures, streams)
        for folder in ("CLIPINF", os.path.join("BACKUP", "CLIPINF")):
            os.makedirs(os.path.join(bdmv, folder), exist_ok=True)
            open(os.path.join(bdmv, folder, f"{number:05d}.clpi"), "wb").write(data)
        info[number] = dict(keys=keys, pictures=pictures, spec=spec)

    def item_times(number, start_frame, frames):
        """in/out at 45 kHz for `frames` frames starting at frame `start_frame` of the clip, taken from the real picture times."""
        pics = sorted(info[number]["pictures"])
        first = pics[start_frame]
        return first // 2, (first + round(90000 * FRAME * frames)) // 2

    def keyframe_pts(number, n):
        return info[number]["keys"][n][1]

    sub_pairs = [(PGS_EN, "eng"), (PGS_DA, "dan")]
    a0, a1 = item_times(0, 0, feature_a)
    b0, b1 = item_times(1, GOP, frames_b)
    c0, c1 = item_times(2, 0, frames_c)
    x0, x1 = item_times(3, 0, 144)
    y0, y1 = item_times(3, 24, 96)                     # 1 s .. 5 s of the extra (keyframes at 24)
    half0, half1 = item_times(3, 0, 12)

    def playlist(path_number, items, marks):
        data = mpls(items, marks)
        for folder in ("PLAYLIST", os.path.join("BACKUP", "PLAYLIST")):
            os.makedirs(os.path.join(bdmv, folder), exist_ok=True)
            open(os.path.join(bdmv, folder, f"{path_number:05d}.mpls"), "wb").write(data)

    feature = [play_item("00000", a0, a1, 1, all_audio, sub_pairs),
               play_item("00001", b0, b1, 6, all_audio, sub_pairs),
               play_item("00002", c0, c1, 1, all_audio, sub_pairs)]
    marks = [(1, 0, a0), (1, 0, a0 + 5 * 45000), (2, 0, a0 + 7 * 45000), (1, 1, b0), (1, 2, c0 + 2 * 45000)]
    playlist(0, feature, marks)
    extra_audio = [(0x1100, "eng", "ac3", 2, 330)]
    playlist(1, [play_item("00003", x0, x1, 1, extra_audio, [])], [(1, 0, x0)])
    playlist(2, feature, marks)
    playlist(3, [play_item("00003", x0, x1, 1, extra_audio, []), play_item("00003", x0, x1, 1, extra_audio, [])], [(1, 0, x0)])
    playlist(4, [play_item("00003", half0, half1, 1, extra_audio, [])], [(1, 0, half0)])
    playlist(5, [play_item("00003", y0, y1, 1, extra_audio, [], angles=["00000"])], [(1, 0, y0)])
    playlist(6, [play_item("00002", c0, c1, 1, all_audio, sub_pairs), play_item("00000", a0, a1, 1, all_audio, sub_pairs)],
             [(1, 0, c0), (1, 1, a0)])
    for n in range(junk):
        # obfuscation-style fragments: a few short pieces of the clips in odd orders
        pieces = []
        for k in range(1 + n % 4):
            number = (n + k) % 3
            first = info[number]["pictures"]
            start = sorted(first)[(n * 7 + k * 13) % 100] // 2
            pieces.append(play_item(f"{number:05d}", start, start + 45000 * (1 + (n + k) % 3), 1, all_audio, sub_pairs))
        playlist(100 + n, pieces, [(1, 0, 0)])

    open(os.path.join(bdmv, "index.bdmv"), "wb").write(index_bdmv("0300" if uhd else "0200"))
    open(os.path.join(bdmv, "MovieObject.bdmv"), "wb").write(movie_object())
    for name in ("index.bdmv", "MovieObject.bdmv"):
        shutil.copy(os.path.join(bdmv, name), os.path.join(bdmv, "BACKUP", name))
    open(os.path.join(bdmv, "META", "DL", "bdmt_eng.xml"), "w").write(
        '<?xml version="1.0" encoding="UTF-8"?>\n<disclib xmlns:di="urn:BDA:bdmv;discinfo"><di:discinfo><di:title>'
        '<di:name>Test Disc Blu-ray</di:name></di:title></di:discinfo></disclib>\n')
    if fake_aacs:
        os.makedirs(os.path.join(out, "AACS"))
        open(os.path.join(out, "AACS", "Unit_Key_RO.inf"), "wb").write(b"test unit key file, not a real one\n")
        open(os.path.join(out, "AACS", "MKB_RO.inf"), "wb").write(b"test MKB, not a real one\n")
        for number in specs:
            scramble(os.path.join(bdmv, "STREAM", f"{number:05d}.m2ts"))
    if bdplus:
        os.makedirs(os.path.join(out, "BDSVM"))
        open(os.path.join(out, "BDSVM", "00000.svm"), "wb").write(b"not a real BD+ file\n")
    shutil.rmtree(work)
    print(f"wrote {out}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    junk = 0
    if "--junk" in sys.argv:
        junk = int(sys.argv[sys.argv.index("--junk") + 1])
    build(sys.argv[1], long="--long" in sys.argv, fake_aacs="--fake-aacs" in sys.argv, uhd="--uhd" in sys.argv,
          bdplus="--bdplus" in sys.argv, junk=junk)
