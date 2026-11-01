#!/usr/bin/env python3
"""Measures a file ripped from the test Blu-ray (Tools/make_test_bd.py): which frames it holds and when, where the audio
beeps fall, when the subtitles appear, what the chapters are.

    python3 -I Tools/measure_rip.py FILE [--json]

Video: every frame's barcode (the frame number in the film) is decoded, so a trim, a lost or doubled frame and a
time-stamp gap all show up. Audio: the tone beeps for 0.15 s at every whole second of film time, so the beep onsets
give the audio's alignment to the picture. Subtitles: packet times. Used by Tools/test_bluray.py.
"""
import array
import json
import subprocess
import sys

FRAME = 1001 / 24000
BAR_W, BAR_H = 600, 56


def run(cmd):
    return subprocess.run(cmd, check=True, capture_output=True).stdout


def probe(path, *args):
    return json.loads(run(["ffprobe", "-v", "error", "-of", "json", *args, path]))


def video_frames(path, stream="v:0"):
    """[(film frame number from the barcode, presentation time in the file)] for every video frame.
    The barcode is read at its scaled size when the file is smaller than the 1920-wide original."""
    width = probe(path, "-select_streams", stream, "-show_entries", "stream=width")["streams"][0]["width"]
    scale = width / 1920
    times = run(["ffprobe", "-v", "error", "-select_streams", stream, "-show_entries", "frame=pts_time,best_effort_timestamp_time",
                 "-of", "csv=p=0", path]).decode().split()
    pts = [float(line.split(",")[0]) for line in times]
    raw = run(["ffmpeg", "-v", "error", "-i", path, "-map", f"0:{stream}", "-fps_mode", "passthrough",
               "-vf", f"crop=iw*0.3125:ih*0.0518:0:0,scale={BAR_W}:{BAR_H}:flags=neighbor,format=gray", "-f", "rawvideo", "-"])
    size = BAR_W * BAR_H
    frames = []
    for i in range(len(raw) // size):
        f = raw[i * size:(i + 1) * size]
        value = 0
        for k in range(14):
            if f[(BAR_H // 2) * BAR_W + k * 40 + 20] >= 128:
                value |= 1 << k
        frames.append(value)
    return list(zip(frames, pts[:len(frames)]))


def audio_onsets(path, index, start_time, rate=48000):
    """Times (in the file) at which a beep begins, for audio stream number `index`."""
    # aresample fills gaps in the audio with silence and places the first sample at time 0 of the file, so
    # sample n is at n / rate in the file's own time (without it, a missing frame would pull everything after it earlier).
    raw = run(["ffmpeg", "-v", "error", "-i", path, "-map", f"0:a:{index}", "-af", "aresample=async=1:first_pts=0",
               "-ac", "1", "-ar", str(rate), "-f", "s16le", "-"])
    samples = array.array("h")
    samples.frombytes(raw[:len(raw) // 2 * 2])
    window = rate // 200
    levels = []
    for i in range(0, len(samples) - window, window):
        block = samples[i:i + window]
        levels.append(sum(abs(v) for v in block) / window)
    if not levels:
        return [], 0
    peak = max(levels)
    onsets, loud = [], False
    for n, level in enumerate(levels):
        if level > peak * 0.3 and not loud:
            onsets.append(n * window / rate)
            loud = True
        elif level < peak * 0.1:
            loud = False
    # tone frequency from zero crossings of the loudest second
    best = max(range(len(levels)), key=lambda n: levels[n])
    segment = samples[best * window:best * window + rate // 20]
    crossings = sum(1 for a, b in zip(segment, segment[1:]) if a < 0 <= b)
    return onsets, crossings * 20


def analyze(path):
    info = probe(path, "-show_streams", "-show_format", "-show_chapters")
    result = {"duration": float(info["format"].get("duration", 0)), "chapters": [], "audio": [], "subs": [], "video": None}
    for c in info.get("chapters", []):
        result["chapters"].append((float(c["start_time"]), float(c["end_time"]), c.get("tags", {}).get("title")))
    a = s = 0
    for st in info["streams"]:
        start = float(st.get("start_time", 0) or 0)
        if st["codec_type"] == "video" and result["video"] is None:
            frames = video_frames(path)
            result["video"] = {"codec": st["codec_name"], "size": (st["width"], st["height"]), "start": start, "frames": frames}
        elif st["codec_type"] == "audio":
            onsets, freq = audio_onsets(path, a, start)
            result["audio"].append({"codec": st["codec_name"], "channels": st["channels"], "start": start, "onsets": onsets,
                                    "frequency": freq, "language": st.get("tags", {}).get("language"),
                                    "default": st["disposition"]["default"]})
            a += 1
        elif st["codec_type"] == "subtitle":
            packets = probe(path, "-select_streams", f"s:{s}", "-show_entries", "packet=pts_time,duration_time,size")["packets"]
            result["subs"].append({"codec": st["codec_name"], "language": st.get("tags", {}).get("language"),
                                   "forced": st["disposition"]["forced"],
                                   "packets": [(float(p["pts_time"]), int(p["size"])) for p in packets]})
            s += 1
    return result


def sequence_problems(frames):
    """Where the film frame numbers do not simply count up by one: [(position, previous, current)]."""
    return [(i, frames[i - 1][0], frames[i][0]) for i in range(1, len(frames)) if frames[i][0] != frames[i - 1][0] + 1]


def time_problems(frames, tolerance=0.004):
    """Where the time between frames is not one frame: [(position, step)]."""
    return [(i, frames[i][1] - frames[i - 1][1]) for i in range(1, len(frames))
            if abs(frames[i][1] - frames[i - 1][1] - FRAME) > tolerance]


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    result = analyze(sys.argv[1])
    frames = result["video"]["frames"]
    if "--json" in sys.argv:
        print(json.dumps(result))
        sys.exit()
    print(f"duration {result['duration']:.3f} s, video {result['video']['codec']} {result['video']['size']}, {len(frames)} frames")
    print(f"first frame {frames[0][0]} at {frames[0][1]:.3f} s, last frame {frames[-1][0]} at {frames[-1][1]:.3f} s")
    jumps, irregular = sequence_problems(frames), time_problems(frames)
    print("frame-number jumps:", (jumps[:6], f"{len(jumps)} in all") if jumps else "none")
    print("time-stamp irregularities:", ([(i, round(v, 3)) for i, v in irregular[:6]], f"{len(irregular)} in all") if irregular else "none")
    for n, a in enumerate(result["audio"]):
        print(f"audio {n}: {a['codec']} {a['channels']} ch, lang {a['language']}, tone ~{a['frequency']} Hz, start {a['start']:.3f}, "
              f"first beeps {[round(t, 3) for t in a['onsets'][:4]]}, {len(a['onsets'])} beeps")
    for n, s in enumerate(result["subs"]):
        print(f"subtitle {n}: {s['codec']} lang {s['language']} forced {s['forced']}, packets at {[round(t, 3) for t, _ in s['packets']]}")
    print("chapters:", [(round(a, 3), round(b, 3)) for a, b, _ in result["chapters"]])
