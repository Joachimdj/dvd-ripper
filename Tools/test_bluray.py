#!/usr/bin/env python3
"""End-to-end tests for Blu-ray support, on synthetic discs only (nothing here touches a real disc or any real key).

    python3 -I Tools/test_bluray.py [--tool PATH/dvdtool] [--app PATH/DVDRipper] [--keep]

Needs ffmpeg and ffprobe, a built dvdtool (swift build, or Tools/build_app.sh) and, for the app-model test, the app
binary. It builds the discs with Tools/make_test_bd.py and the stand-in library Tools/aacs_stub.c, rips with the
command line and through the app model (DVDRIPPER_OPEN and friends), and MEASURES every output with
Tools/measure_rip.py: frame numbers from the picture's barcode, audio beeps against the picture, subtitle times,
chapters. Exit status 0 when everything passed.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import measure_rip as m   # noqa: E402

FRAME = m.FRAME
failures, passed = [], 0


def check(name, ok, detail=""):
    global passed
    if ok:
        passed += 1
        print(f"  ok   {name}")
    else:
        failures.append(name)
        print(f"  FAIL {name}  {detail}")


def near(a, b, tolerance):
    return abs(a - b) <= tolerance


def find(candidates):
    return next((c for c in candidates if os.path.exists(c)), None)


def run(tool, *args, env=None, check_status=False):
    full = dict(os.environ)
    for key, value in (env or {}).items():
        if value is None:
            full.pop(key, None)
        else:
            full[key] = value
    p = subprocess.run([tool, *args], capture_output=True, text=True, env=full)
    return p.returncode, p.stdout + p.stderr


def rip(tool, disc, out, *args, env=None):
    before = set(os.listdir(out)) if os.path.isdir(out) else set()
    code, text = run(tool, "rip", disc, "--out", out, *args, env=env)
    new = sorted(set(os.listdir(out)) - before) if os.path.isdir(out) else []
    return code, text, [os.path.join(out, n) for n in new]


def sequence(frames):
    return [f for f, _ in frames]


def sync_deviation(result, index):
    """Largest distance of a beep from where the picture says it belongs (whole seconds of film time)."""
    frames = result["video"]["frames"]
    t0 = frames[0][0] * FRAME
    out0 = frames[0][1]
    worst = 0
    for onset in result["audio"][index]["onsets"]:
        # the beep for film second s should be at out0 + s - t0
        s = round(onset - out0 + t0)
        worst = max(worst, abs(onset - (out0 + s - t0)))
    return worst


def main():
    args = sys.argv[1:]
    tool = args[args.index("--tool") + 1] if "--tool" in args else find(
        [f"{ROOT}/build/dvdtool", f"{ROOT}/.build/release/dvdtool", f"{ROOT}/.build/debug/dvdtool"])
    app = args[args.index("--app") + 1] if "--app" in args else find(
        [f"{ROOT}/build/DVD Ripper.app/Contents/MacOS/DVDRipper", f"{ROOT}/.build/release/DVDRipper", f"{ROOT}/.build/debug/DVDRipper"])
    if not tool:
        sys.exit("no dvdtool found: run `swift build` first")
    work = tempfile.mkdtemp(prefix="bdtest-")
    keep = "--keep" in args
    print("working in", work)
    py = sys.executable

    def make(name, *extra):
        path = os.path.join(work, name)
        subprocess.run([py, "-I", f"{HERE}/make_test_bd.py", path, *extra], check=True, capture_output=True)
        return path

    stub_dir = os.path.join(work, "aacs")
    os.makedirs(stub_dir)
    subprocess.run(["clang", "-dynamiclib", "-o", f"{stub_dir}/libaacs_stub.dylib", f"{HERE}/aacs_stub.c"], check=True)
    open(f"{stub_dir}/good.cfg", "w").write("STUB-KEYDB-OK\n")
    open(f"{stub_dir}/bad.cfg", "w").write("nothing for this disc\n")
    stub = {"DVDRIPPER_AACS_LIBRARY": f"{stub_dir}/libaacs_stub.dylib", "DVDRIPPER_KEYDB": f"{stub_dir}/good.cfg"}

    bd = make("TESTBD")
    out = os.path.join(work, "out")
    os.makedirs(out)

    # ------------------------------------------------------------------ scan
    print("scan")
    code, text = run(tool, "scan", bd, "--all")
    titles = re.findall(r"^Playlist (\d+)  ", text, re.M)
    check("lists the playlists that are real titles (00000, 00001, 00005, 00006)", titles == ["00000", "00001", "00005", "00006"], titles)
    check("hides the duplicate", "00002  0:24  same as playlist 00000" in text)
    check("hides the loop", re.search(r"00003 .*loop", text) is not None)
    check("hides the one that is under a second", re.search(r"00004 .*shorter than 1 second", text) is not None)
    check("names the disc from its folder", text.startswith("TESTBD: 4 playlists"))
    check("1080p H.264 and three clips on the feature", "0:24 · 4 chapters · 1080p H.264 · 23.976 fps · 3 clips" in text, text[:300])
    check("language names and codecs", "audio    0x1100: 1. English · AC-3 Surround" in text and "audio    0x1102: 3. German · LPCM Stereo" in text)
    check("chapters (the link point is not one)", "chapters: 0:00 0:05 0:10 0:20" in text)
    check("subtitles listed", "subtitle 0x1200: 1. English" in text and "subtitle 0x1201: 2. Danish" in text)
    check("multi-angle item reads as its first angle", "Playlist 00005  0:04" in text)
    for variant, path in (("BDMV folder itself", f"{bd}/BDMV"), ("lower-case folder name", None)):
        if path:
            c, t = run(tool, "scan", path)
            check(f"opens the {variant}", t.startswith("TESTBD: 4 playlists"), t[:80])

    # ------------------------------------------------------------------ the whole feature, copied
    print("rip: feature, original quality, all tracks")
    code, text, files = rip(tool, bd, out, "--title", "0", "--profile", "bd-mkv-copy", "--audio", "0,1,2", "--subs", "0,1")
    check("rip succeeded", code == 0 and len(files) == 1, text[-200:])
    r = m.analyze(files[0])
    frames = r["video"]["frames"]
    check("all 576 frames, in order, none doubled or lost across both joins", sequence(frames) == list(range(576)), m.sequence_problems(frames)[:3])
    check("time stamps one frame apart everywhere (seamless join, 3 s forward jump)", not m.time_problems(frames), m.time_problems(frames)[:3])
    check("duration matches the playlist (24.02 s)", near(r["duration"], 24.024, 0.06), r["duration"])
    check("three audio tracks with their languages", [a["language"] for a in r["audio"]] == ["eng", "dan", "deu"])
    check("each track is the right sound (440, 880, 660 Hz)", [round(a["frequency"], -1) for a in r["audio"]] == [440, 880, 660], [a["frequency"] for a in r["audio"]])
    check("original codecs kept; LPCM becomes FLAC", [a["codec"] for a in r["audio"]] == ["ac3", "ac3", "flac"])
    check("5.1 kept as 5.1", r["audio"][0]["channels"] == 6)
    check("a beep at every second, none lost", all(len(a["onsets"]) in (24, 25) for a in r["audio"]), [len(a["onsets"]) for a in r["audio"]])
    check("audio stays with the picture (within 40 ms) through two joins", all(sync_deviation(r, i) <= 0.04 for i in range(3)),
          [round(sync_deviation(r, i), 3) for i in range(3)])
    check("first audio track is the default", r["audio"][0]["default"] == 1 and r["audio"][1]["default"] == 0)
    subs = r["subs"]
    check("two PGS subtitle tracks, copied as they are", [s["codec"] for s in subs] == ["hdmv_pgs_subtitle"] * 2 and [s["language"] for s in subs] == ["eng", "dan"])
    expected_en = [3.0, 5.0, 10.01 + 3.0, 10.01 + 5.0, 18.018 + 2.0, 18.018 + 4.0]
    shown = [t for t, _ in subs[0]["packets"]]
    check("subtitle times follow the film (en)", all(any(near(t, e + 0.005, 0.03) for t in shown) for e in expected_en), [round(t, 3) for t in shown])
    expected_da = [7.0, 9.0, 10.01 + 5.0, 10.01 + 7.0, 18.018 + 1.0, 18.018 + 1.5]
    shown = [t for t, _ in subs[1]["packets"]]
    check("subtitle times follow the film (da)", all(any(near(t, e + 0.005, 0.03) for t in shown) for e in expected_da), [round(t, 3) for t in shown])
    starts = [round(a, 2) for a, b, _ in r["chapters"]]
    check("four chapters at 0, 5, 10.01 and 20.02 s", len(starts) == 4 and all(near(s, e + 0.005, 0.03) for s, e in zip(starts, [0, 5, 10.01, 20.02])), starts)
    # does the subtitle really draw? decode the PGS track over the picture and look at the bar's pixels
    def bar_visible(path, stream, t, y, x=300):
        """Grey level of one pixel of the picture with subtitle track `stream` drawn over it, at time t (decoded from the start)."""
        raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-filter_complex",
                              f"[0:v:0][0:s:{stream}]overlay,select=between(t\\,{t}\\,{t + 0.05}),format=gray[o]", "-map", "[o]",
                              "-fps_mode", "passthrough", "-frames:v", "1", "-f", "rawvideo", "-"], capture_output=True).stdout
        return raw[y * 1920 + x] if len(raw) >= 1920 * 1080 else None
    inside = bar_visible(files[0], 0, 4.0 + 0.005, 930)
    outside = bar_visible(files[0], 0, 1.0, 930)
    check("the English subtitle bar is drawn at 4 s and gone at 1 s", inside is not None and outside is not None and inside > 200 and outside < 200, (inside, outside))

    # ------------------------------------------------------------------ trims, re-encoded
    print("rip: trim across both joins, re-encoded (H.264 + AAC)")
    code, text, files = rip(tool, bd, out, "--title", "0", "--profile", "mkv-h264", "--start", "8.5", "--end", "21.0", "--audio", "0,1", "--subs", "0,1")
    check("rip succeeded", code == 0 and len(files) == 1, text[-200:])
    r = m.analyze(files[0])
    frames = r["video"]["frames"]
    first = round(8.5 / FRAME)
    check("starts at the frame for 8.5 s (±1)", abs(frames[0][0] - first) <= 1, frames[0])
    check("12.5 s long (±1 frame)", abs(len(frames) - round(12.5 / FRAME)) <= 1, len(frames))
    check("frames in order, no jumps", sequence(frames) == list(range(frames[0][0], frames[0][0] + len(frames))), m.sequence_problems(frames)[:3])
    check("two audio tracks, AAC, kept languages", [(a["codec"], a["language"]) for a in r["audio"]] == [("aac", "eng"), ("aac", "dan")])
    check("audio against picture within 90 ms (AAC priming)", all(sync_deviation(r, i) <= 0.09 for i in range(2)), [round(sync_deviation(r, i), 3) for i in range(2)])
    check("subtitles kept inside the range", len(r["subs"]) == 2 and any(near(t, 13.01 - 8.5 + 0.0, 0.05) for t, _ in r["subs"][0]["packets"]), [round(t, 2) for t, _ in r["subs"][0]["packets"]])
    check("chapters re-timed to the trim", abs(r["chapters"][0][0]) < 0.05 and near(r["chapters"][1][0], 1.51, 0.05), r["chapters"][:2])

    print("rip: trim that starts in the middle of a GOP, original quality")
    code, text, files = rip(tool, bd, out, "--title", "0", "--profile", "bd-mkv-copy", "--start", "12.5", "--end", "21.0", "--audio", "0")
    r = m.analyze(files[0])
    frames = r["video"]["frames"]
    check("video starts on a keyframe at or after 12.5 s", frames[0][0] % 24 == 0 and frames[0][0] * FRAME >= 12.5 - 0.05 and frames[0][0] * FRAME <= 12.5 + 2.1, frames[0])
    check("no frame lost or doubled after that", sequence(frames) == list(range(frames[0][0], frames[0][0] + len(frames))), m.sequence_problems(frames)[:3])
    check("audio against picture within 40 ms", sync_deviation(r, 0) <= 0.04, sync_deviation(r, 0))
    check("no subtitles when none were asked for", not r["subs"])

    print("rip: trim inside the last item only")
    code, text, files = rip(tool, bd, out, "--title", "0", "--profile", "mkv-h264", "--start", "19.0", "--end", "23.0", "--audio", "0")
    r = m.analyze(files[0])
    frames = r["video"]["frames"]
    check("4 s from film second 19 (±1 frame)", abs(frames[0][0] - round(19.0 / FRAME)) <= 1 and abs(len(frames) - round(4 / FRAME)) <= 1, (frames[0], len(frames)))
    check("in order", sequence(frames) == list(range(frames[0][0], frames[0][0] + len(frames))))

    # ------------------------------------------------------------------ other playlists
    print("rip: playlist with a backward jump (clip 2 then clip 0)")
    code, text, files = rip(tool, bd, out, "--title", "6", "--profile", "bd-mkv-copy", "--audio", "0,1,2", "--subs", "0")
    r = m.analyze(files[0])
    frames = r["video"]["frames"]
    check("432..575 then 0..239, one designed jump", sequence(frames) == list(range(432, 576)) + list(range(240)), m.sequence_problems(frames)[:3])
    check("time stamps continuous across the jump", not m.time_problems(frames), m.time_problems(frames)[:3])
    check("duration 16.02 s", near(r["duration"], 16.016, 0.06), r["duration"])
    check("audio continuous (beeps at film seconds of each part)", all(len(a["onsets"]) >= 15 for a in r["audio"]), [len(a["onsets"]) for a in r["audio"]])

    print("rip: the extra (one audio track, no subtitles), MP4")
    code, text, files = rip(tool, bd, out, "--title", "1", "--profile", "bd-mp4-h264", "--height", "720")
    r = m.analyze(files[0])
    frames = r["video"]["frames"]
    check("mp4 written", files[0].endswith(".mp4"))
    check("720p H.264, stereo AAC", r["video"]["size"] == (1280, 720) and r["audio"][0]["codec"] == "aac" and len(r["audio"]) == 1, (r["video"]["size"], [a["codec"] for a in r["audio"]]))
    check("not downmixed beyond the source (stereo stays stereo)", r["audio"][0]["channels"] == 2)
    check("barcode 6000..6143, all there", sequence(frames) == list(range(6000, 6144)), (frames[0], frames[-1], len(frames)))

    print("rip: multi-angle playlist")
    code, text, files = rip(tool, bd, out, "--title", "5", "--profile", "bd-mkv-copy")
    r = m.analyze(files[0])
    frames = r["video"]["frames"]
    check("angle 1 (96 frames from 6024)", sequence(frames) == list(range(6024, 6120)), (frames[0], frames[-1], len(frames)))

    print("rip: two playlists merged into one file")
    code, text, files = rip(tool, bd, out, "--merge", "0,1", "--profile", "bd-mkv-copy")
    r = m.analyze(files[0])
    frames = r["video"]["frames"]
    check("feature then extra: 576 + 144 frames, one designed jump", sequence(frames) == list(range(576)) + list(range(6000, 6144)), m.sequence_problems(frames)[:3])
    check("time stamps continuous", not m.time_problems(frames), m.time_problems(frames)[:3])
    check("duration 30.03 s", near(r["duration"], 30.03, 0.08), r["duration"])

    # ------------------------------------------------------------------ hardware encoder
    print("rip: VideoToolbox hardware encoding, 4 s")
    code, text, files = rip(tool, bd, out, "--title", "0", "--profile", "bd-mkv-h264-hw", "--start", "2", "--end", "6", "--audio", "0")
    check("hardware encode ran (or VideoToolbox is not available here)", code == 0 or "videotoolbox" in text.lower(), text[-200:])
    if code == 0:
        r = m.analyze(files[0])
        size = os.path.getsize(files[0])
        check("1080p H.264 at a bitrate fit for 1080p, not a DVD one (> 3 Mbit/s)", r["video"]["size"] == (1920, 1080) and size * 8 / r["duration"] > 3e6, (r["video"]["size"], size * 8 / r["duration"]))
        check("5.1 AC-3 kept by the profile", r["audio"][0]["codec"] == "ac3" and r["audio"][0]["channels"] == 6, (r["audio"][0]["codec"], r["audio"][0]["channels"]))

    # ------------------------------------------------------------------ preview and crop
    print("preview/crop path")
    code, text = run(tool, "crop", bd, "--title", "0", "--at", "12")
    check("crop detection runs on a Blu-ray title", code == 0 and "crop margins" in text, text[-200:])

    # ------------------------------------------------------------------ ISO
    print("ISO image")
    iso = os.path.join(work, "TESTBD.iso")
    p = subprocess.run(["hdiutil", "create", "-srcfolder", bd, "-fs", "UDF", "-volname", "TESTBD", "-format", "UDTO", "-ov", os.path.join(work, "TESTBD_img")],
                       capture_output=True, text=True)
    produced = os.path.join(work, "TESTBD_img.cdr")
    if os.path.exists(produced):
        os.rename(produced, iso)
    check("ISO made", os.path.exists(iso), p.stderr)
    code, text = run(tool, "scan", iso)
    check("scans the ISO like the folder", text.startswith("TESTBD: 4 playlists"), text[:120])
    code, text, files = rip(tool, iso, out, "--title", "0", "--profile", "bd-mkv-copy", "--start", "2", "--end", "10", "--audio", "0", "--subs", "0")
    r = m.analyze(files[0]) if files else None
    check("rips from the ISO", code == 0 and r is not None and len(r["video"]["frames"]) > 150, text[-150:])
    mounts = subprocess.run(["hdiutil", "info"], capture_output=True, text=True).stdout
    check("the ISO is detached again afterwards", "dvdripper-mounts" not in mounts and "TESTBD.iso" not in mounts, "image still attached")

    # ------------------------------------------------------------------ copy profiles
    print("folder and ISO copies")
    code, text, files = rip(tool, bd, out, "--profile", "bd-folder")
    copy = files[0] if files else ""
    def listing(root):
        return sorted((os.path.relpath(os.path.join(d, f), root), os.path.getsize(os.path.join(d, f)))
                      for d, _, fs in os.walk(root) for f in fs if not f.startswith("."))
    bd_files = [(p, s) for p, s in listing(bd)]
    check("folder copy has every file, same sizes", code == 0 and listing(copy) == bd_files, text[-150:])
    code, text, files = rip(tool, bd, out, "--profile", "bd-iso")
    check("ISO copy made", code == 0 and files and files[0].endswith(".iso") and os.path.getsize(files[0]) > 50e6, text[-150:])

    # ------------------------------------------------------------------ encrypted discs, with the stand-in library
    print("AACS (stand-in library; no real keys)")
    enc = make("TESTENC", "--fake-aacs")
    code, text = run(tool, "scan", enc, env={"DVDRIPPER_AACS_LIBRARY": "", "DVDRIPPER_KEYDB": ""})
    check("without libaacs: says what to install", "libaacs is not installed" in text and "brew install libaacs" in text, text[:300])
    code, text, _ = rip(tool, enc, out, "--title", "0", "--profile", "bd-mkv-copy", env={"DVDRIPPER_AACS_LIBRARY": "", "DVDRIPPER_KEYDB": ""})
    check("and does not rip", code != 0 and "libaacs is not installed" in text)
    import hashlib
    code, text = run(tool, "scan", enc, env=stub)
    shown = re.search(r"disc ID \(AACS\): ([0-9A-F]{40})", text)
    expected_id = hashlib.sha1(open(os.path.join(enc, "AACS", "Unit_Key_RO.inf"), "rb").read()).hexdigest().upper()
    check("the disc ID shown is the SHA-1 of Unit_Key_RO.inf", shown is not None and shown.group(1) == expected_id, text[:200])
    code, text = run(tool, "scan", enc, env={**stub, "DVDRIPPER_KEYDB": ""})
    check("libaacs but no KEYDB.cfg: says where to put it", "found no key file" in text and "KEYDB.cfg" in text, text[:300])
    code, text = run(tool, "scan", enc, env={**stub, "DVDRIPPER_KEYDB": f"{stub_dir}/bad.cfg"})
    check("key file without this disc: names the disc ID", re.search(r"no usable key for it \(disc ID [0-9A-F]{40}\)", text) is not None, text[:300])
    code, text = run(tool, "scan", enc, env={**stub, "AACS_STUB_MODE": "mmc"})
    check("drive/volume-ID failure explained", "volume ID" in text, text[:300])
    code, text = run(tool, "scan", enc, env=stub)
    check("with library and key file: unlocked", "unlocked through libaacs" in text, text[:200])
    code, text, files = rip(tool, enc, out, "--title", "0", "--profile", "bd-mkv-copy", "--audio", "0,1,2", "--subs", "0,1", env=stub)
    r = m.analyze(files[0]) if files else None
    check("decrypted rip is the same as the unprotected one", r is not None and sequence(r["video"]["frames"]) == list(range(576)) and not m.time_problems(r["video"]["frames"])
          and [round(a["frequency"], -1) for a in r["audio"]] == [440, 880, 660], text[-150:])
    check("beeps still in sync after decryption", r is not None and all(sync_deviation(r, i) <= 0.04 for i in range(3)))
    code, text, files = rip(tool, enc, out, "--title", "0", "--profile", "bd-mkv-copy", env={**stub, "AACS_STUB_MODE": "title2"})
    r = m.analyze(files[0]) if files else None
    check("a disc whose unit key depends on the title selection is found and decrypted", r is not None and sequence(r["video"]["frames"]) == list(range(576)), text[-150:])
    code, text, files = rip(tool, enc, out, "--title", "0", "--profile", "bd-mkv-copy", env={**stub, "AACS_STUB_MODE": "wrongkey"})
    check("a wrong key is refused, no damaged file left", code != 0 and not files and "no usable key" in text, (code, files, text[-150:]))
    code, text, files = rip(tool, enc, out, "--profile", "bd-folder", env=stub)
    check("folder copy of an encrypted disc is refused with a reason", code != 0 and "still be encrypted" in text, text[-150:])
    uhd = make("TESTUHD", "--fake-aacs", "--uhd")
    code, text = run(tool, "scan", uhd, env=stub)
    check("Ultra HD (AACS 2) recognised and declined", "Ultra HD" in text and "NOT SUPPORTED" in text, text[:200])
    code, text, files = rip(tool, uhd, out, "--title", "0", "--profile", "bd-mkv-copy", env=stub)
    check("and not ripped", code != 0 and not files)
    plus = make("TESTPLUS", "--fake-aacs", "--bdplus")
    code, text = run(tool, "scan", plus, env=stub)
    check("BD+ recognised and declined", "BD+" in text and "NOT SUPPORTED" in text, text[:200])

    # ------------------------------------------------------------------ the real libaacs, when it is installed
    real_lib = find(["/opt/homebrew/lib/libaacs.0.dylib", "/usr/local/lib/libaacs.0.dylib", "/opt/local/lib/libaacs.0.dylib"])
    if real_lib:
        print("AACS (the real libaacs. The test disc has placeholder AACS files, so this checks loading, the calls, the error")
        print("      code and text, and the quiet log. It cannot reach the key lookup or the decryption: that needs a real disc)")
        import time
        none = {"DVDRIPPER_AACS_LIBRARY": None, "DVDRIPPER_KEYDB": ""}
        code, text = run(tool, "libs", env={"DVDRIPPER_AACS_LIBRARY": None})
        check("libaacs is found without any setting", re.search(r"libaacs:\s+/\S*libaacs", text) is not None, text)
        t = time.time()
        code, text = run(tool, "scan", enc, env=none)
        check("an invalid AACS folder is reported as damaged, with libaacs' own words", "AACS files on the disc are damaged" in text and "Corrupt disc" in text, text[:300])
        check("the library's own log stays quiet", "aacs.c:" not in text, text[:200])
        check("and the answer comes quickly (< 5 s)", time.time() - t < 5, f"{time.time() - t:.1f} s")
        code, text = run(tool, "scan", enc, env={**none, "DVDRIPPER_DEBUG": "1"})
        check("with DVDRIPPER_DEBUG the library's log is shown", "aacs.c:" in text)
        code, text, files = rip(tool, enc, out, "--title", "0", "--profile", "bd-mkv-copy", env=none)
        check("no rip, no file", code != 0 and not files and "damaged" in text, (code, files, text[-200:]))
    else:
        print("AACS (the real libaacs): skipped, not installed")

    # ------------------------------------------------------------------ a DVD with unreadable sectors (simulated)
    print("DVD with unreadable sectors (simulated: DVDRIPPER_FAKE_BAD_SECTORS makes sectors fail through libdvdread)")
    import array
    dvd = os.path.join(work, "TESTDVD")
    subprocess.run([py, "-I", f"{HERE}/make_test_dvd.py", dvd], check=True, capture_output=True)
    lib = {"DVDRIPPER_FORCE_LIBRARY": "1"}
    bad = {**lib, "DVDRIPPER_FAKE_BAD_SECTORS": "1:650,1:651,1:1500"}
    dvd_out = os.path.join(work, "dvdout")
    os.makedirs(dvd_out)
    code, text = run(tool, "scan", dvd, env=bad)
    check("a disc with a few bad sectors in the film still counts as unlocked", "unlocked through libdvdread" in text, text[:200])

    code, text, files = rip(tool, dvd, dvd_out, "--title", "1", "--profile", "mkv-h264", "--audio", "0", env=bad)
    check("without skipping the rip stops at the first unreadable sector, and says so plainly",
          code != 0 and not files and "could not read sector 650" in text and "copy-protected" not in text, (code, files, text[-200:]))
    check("and says what to try (the command line prints the same advice as the app's explanation)",
          "What to try:" in text and "Skip up to" in text, text[-400:])
    code, text, files = rip(tool, dvd, dvd_out, "--title", "1", "--profile", "mkv-h264", "--audio", "0", "--skip", "2", env=bad)
    check("with too low a limit it stops, naming the limit, and leaves no file", code != 0 and not files and "more than 2 unreadable sectors" in text, (code, files, text[-200:]))

    code, text, files = rip(tool, dvd, dvd_out, "--title", "1", "--profile", "mkv-h264", "--audio", "0", "--skip", "10", env=bad)
    damaged = files[0] if files else None
    check("with room to skip, the rip finishes", code == 0 and damaged is not None, text[-300:])
    warning = re.search(r"WARNING: (.*)", text)
    check("it warns, counting 3 sectors and saying where (neighbours as one spot)",
          warning is not None and "3 unreadable sectors" in warning.group(1) and "sectors 650 to 651" in warning.group(1) and "sector 1500" in warning.group(1),
          warning.group(1) if warning else text[-300:])
    clean_dir = os.path.join(work, "dvdclean")
    os.makedirs(clean_dir)
    code, text, files = rip(tool, dvd, clean_dir, "--title", "1", "--profile", "mkv-h264", "--audio", "0", "--skip", "10", env=lib)
    clean = files[0] if files else None
    check("a clean disc with the same setting reports nothing", code == 0 and "WARNING" not in text, text[-200:])
    def frames(path):
        return int(subprocess.run(["ffprobe", "-v", "error", "-count_frames", "-select_streams", "v", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", path],
                                  capture_output=True, text=True).stdout.strip() or 0)
    def audio_times(path):
        out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "packet=pts_time", "-of", "csv=p=0", path],
                             capture_output=True, text=True).stdout.split()
        return [float(x.strip(",")) for x in out]
    if damaged and clean:
        check("the picture has every frame (525)", frames(damaged) == frames(clean) == 525, (frames(damaged), frames(clean)))
        a, b = audio_times(damaged), audio_times(clean)
        shifted = [i for i in range(min(len(a), len(b))) if abs(a[i] - b[i]) > 0.002]
        check("the sound after the gap is not pulled early: same packets, same times as the clean rip", len(a) == len(b) and not shifted, (len(a), len(b), len(shifted)))
        # the gap is silence: find the longest near-silent stretch and compare it with the place the warning names
        raw = subprocess.run(["ffmpeg", "-v", "error", "-i", damaged, "-map", "0:a:0", "-ac", "1", "-ar", "8000", "-f", "s16le", "-"], capture_output=True).stdout
        pcm = array.array("h")
        pcm.frombytes(raw[:len(raw) // 2 * 2])
        best, run_start, longest = 0, None, (0, 0)
        for i, v in enumerate(pcm):
            if abs(v) < 40:
                run_start = i if run_start is None else run_start
                if i - run_start > longest[1] - longest[0]: longest = (run_start, i)
            else:
                run_start = None
        gap_at = (longest[0] + longest[1]) / 2 / 8000
        said = re.search(r"about (\d+):(\d+) \(sector 1500\)", warning.group(1)) if warning else None
        said_s = int(said.group(1)) * 60 + int(said.group(2)) if said else -99
        check("the place named for sector 1500 matches where the silence really is (within 1.5 s)", abs(gap_at - said_s) < 1.5, f"silence at {gap_at:.2f} s, warning says {said_s} s")

    # a disc with unreadable stretches *between* its video blocks, which a player never reads (it follows the blocks' pointers)
    gap_disc = os.path.join(work, "TESTGAPS")
    subprocess.run([py, "-I", f"{HERE}/make_test_dvd.py", gap_disc, "--gaps"], check=True, capture_output=True)
    def vob_sectors(path_root, vts):
        data = b""
        for part in (1, 2):
            f = os.path.join(path_root, "VIDEO_TS", f"VTS_{vts:02d}_{part}.VOB")
            if os.path.exists(f):
                data += open(f, "rb").read()
        return [data[i:i + 2048] for i in range(0, len(data), 2048)]
    junk = [i for i, sec in enumerate(vob_sectors(gap_disc, 1)) if sec == b"\xff" * 2048]
    gaps_bad = {**lib, "DVDRIPPER_FAKE_BAD_SECTORS": ",".join(f"1:{i}" for i in junk)}
    code, text = run(tool, "navwalk", gap_disc, "--title", "1", "--steps", "400", env=lib)
    check("the navigation walk finds the gaps and the pointers agree", "gap of 6 sectors" in text and "DISAGREES" not in text and "back pointer agrees" in text, text[:300])
    code, text = run(tool, "scan", gap_disc, env=gaps_bad)
    check("a disc whose gaps are unreadable still counts as unlocked", "unlocked through libdvdread" in text, text[:200])
    gap_out = os.path.join(work, "gapout")
    os.makedirs(gap_out)
    code, text, files = rip(tool, gap_disc, gap_out, "--title", "1", "--profile", "mkv-h264", "--audio", "0", env=gaps_bad)
    gap_file = files[0] if files else None
    check("with every gap sector unreadable the rip still finishes, with the default (no skipping)", code == 0 and gap_file is not None, text[-300:])
    check("and reports the gaps as passed over, not as damage", f"{len(junk)} sectors that the disc" in text and "WARNING" not in text, (len(junk), text[-300:]))
    ref_dir = os.path.join(work, "gapref")
    os.makedirs(ref_dir)
    code, text, ref_files = rip(tool, dvd, ref_dir, "--title", "1", "--profile", "mkv-h264", "--audio", "0", env=lib)   # same settings, clean disc
    reference = ref_files[0] if ref_files else None
    if gap_file and reference:
        a, b = audio_times(gap_file), audio_times(reference)
        off = [i for i in range(min(len(a), len(b))) if abs(a[i] - b[i]) > 0.002]
        check("the film is the same as a clean rip of the disc without gaps: 525 frames, the same sound packets at the same times",
              frames(gap_file) == 525 and len(a) == len(b) and not off, (frames(gap_file), len(a), len(b), len(off)))
    code, text, files = rip(tool, gap_disc, gap_out, "--title", "1", "--profile", "mkv-h264", "--audio", "0", "--skip", "3",
                            env={**lib, "DVDRIPPER_FAKE_BAD_SECTORS": "1:100"})
    check("damage inside a block is still skipped and reported on a disc that has gaps", code == 0 and "sector 100" in text and "WARNING" in text, text[-300:])

    # a trim whose seek lands on an unreadable spot: the seek gives up and the rip reads from the start of the cell
    seek_out = os.path.join(work, "seekout")
    os.makedirs(seek_out)
    code, text, files = rip(tool, dvd, seek_out, "--title", "1", "--profile", "mkv-h264", "--audio", "0", "--start", "10", "--end", "14", "--skip", "5",
                            env={**lib, "DVDRIPPER_FAKE_BAD_SECTORS": "1:837"})
    seek_file = files[0] if files else None
    seek_duration = float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", seek_file],
                                         capture_output=True, text=True).stdout.strip() or 0) if seek_file else 0
    check("a trim whose seek meets an unreadable sector still gives the 4 s asked for (and names the sector)",
          code == 0 and abs(seek_duration - 4.0) < 0.3 and "sector 837" in text, (code, seek_duration, text[-250:]))

    # the app model: the setting, the live count and the notice at the end
    log_path = os.path.expanduser("~/Library/Logs/DVD Ripper/failures.log")
    log_mtime = os.path.getmtime(log_path) if os.path.exists(log_path) else None
    if app:
        app_dvd = os.path.join(work, "appdvd")
        os.makedirs(app_dvd)
        env = dict(os.environ, **bad, DVDRIPPER_OPEN=dvd, DVDRIPPER_RIP="1", DVDRIPPER_PROFILE="mkv-h264", DVDRIPPER_TITLE="1",
                   DVDRIPPER_OUT=app_dvd, DVDRIPPER_AUDIO_LANGS="en", DVDRIPPER_SUB_LANGS="", DVDRIPPER_SKIP="10")
        p = subprocess.run([app], capture_output=True, text=True, env=env, timeout=300)
        check("the app model finishes the rip and tells the user what was left out",
              "summary: Done" in p.stdout and "with skipped sectors" in p.stdout and "notice:" in p.stdout and "Places in the file" in p.stdout, p.stdout[-400:])
        # a drive that stalls on one read (simulated: 25 s) while the rip waits behind it: the app must say so, and stop previews
        app_slow = os.path.join(work, "appslow")
        os.makedirs(app_slow)
        env2 = dict(os.environ, **lib, DVDRIPPER_FAKE_SLOW_READ="1:300:25", DVDRIPPER_OPEN=dvd, DVDRIPPER_RIP="1", DVDRIPPER_PROFILE="mkv-h264",
                    DVDRIPPER_TITLE="1", DVDRIPPER_OUT=app_slow, DVDRIPPER_AUDIO_LANGS="en", DVDRIPPER_SUB_LANGS="", DVDRIPPER_SKIP="10")
        p = subprocess.run([app], capture_output=True, text=True, env=env2, timeout=300)
        notes = re.search(r"drive notes: (\[.*\])", p.stdout)
        check("while the drive stalls the app says so, with how long",
              notes is not None and "retrying one read" in notes.group(1), (notes.group(1)[:200] if notes else p.stdout[-300:]))
        check("previews are paused once the drive is slow", "previews paused: true" in p.stdout, p.stdout[-300:])
        check("and the rip still finishes when the drive answers", "summary: Done" in p.stdout, p.stdout[-300:])
        app_dvd2 = os.path.join(work, "appdvd2")
        os.makedirs(app_dvd2)
        env.update(DVDRIPPER_OUT=app_dvd2, DVDRIPPER_SKIP="0")
        p = subprocess.run([app], capture_output=True, text=True, env=env, timeout=300)
        check("with the setting at 0 the app model stops at the first one", "summary: 0 done, 1 failed" in p.stdout, p.stdout[-300:])
        check("a scripted run leaves nothing in the user's failure log",
              (not os.path.exists(log_path)) or (os.path.getmtime(log_path) == log_mtime), log_path)

    # ------------------------------------------------------------------ many playlists
    print("obfuscation-style disc with 300 extra playlists")
    junk = make("TESTJUNK", "--junk", "300")
    import time
    t = time.time()
    code, text = run(tool, "scan", junk)
    elapsed = time.time() - t
    count = len(re.findall(r"^Playlist ", text, re.M))
    check("scan stays quick (< 5 s)", elapsed < 5, f"{elapsed:.1f} s")
    check("the real titles are still there", all(n in re.findall(r"^Playlist (\d+)", text, re.M) for n in ("00000", "00001", "00006")), count)

    # ------------------------------------------------------------------ the app model
    if app:
        print("app model (DVDRIPPER_OPEN hooks)")
        app_out = os.path.join(work, "appout")
        os.makedirs(app_out)
        env = dict(os.environ, DVDRIPPER_OPEN=bd, DVDRIPPER_RIP="1", DVDRIPPER_PROFILE="bd-mkv-copy", DVDRIPPER_TITLE="0",
                   DVDRIPPER_OUT=app_out, DVDRIPPER_AUDIO_LANGS="en,da", DVDRIPPER_SUB_LANGS="en", DVDRIPPER_START="2", DVDRIPPER_END="14")
        p = subprocess.run([app], capture_output=True, text=True, env=env, timeout=300)
        files = [os.path.join(app_out, n) for n in os.listdir(app_out)]
        check("the app model rips the playlist", "summary: Done" in p.stdout and len(files) == 1, p.stdout[-300:] + p.stderr[-200:])
        if files:
            r = m.analyze(files[0])
            check("with the languages chosen (en, da audio; en subtitles)", [a["language"] for a in r["audio"]] == ["eng", "dan"] and [s["language"] for s in r["subs"]] == ["eng"],
                  ([a["language"] for a in r["audio"]], [s["language"] for s in r["subs"]]))
            check("trimmed (12 s)", near(r["duration"], 12.0, 0.1), r["duration"])
        app_out2 = os.path.join(work, "appout2")
        os.makedirs(app_out2)
        env.update(DVDRIPPER_OUT=app_out2, DVDRIPPER_PLEX_TITLE="Test Disc", DVDRIPPER_PLEX_YEAR="2024", DVDRIPPER_PROFILE="bd-mkv-h264-hw",
                   DVDRIPPER_END="6", DVDRIPPER_START="2")
        p = subprocess.run([app], capture_output=True, text=True, env=env, timeout=300)
        plex = os.path.join(app_out2, "Movies", "Test Disc (2024)", "Test Disc (2024).mkv")
        check("Plex naming applies to a Blu-ray rip", os.path.exists(plex), p.stdout[-300:])
        # a rip long enough for the speed readout (it needs a few seconds of progress before it can say a speed)
        long_disc = make("TESTLONG", "--long")
        app_out3 = os.path.join(work, "appout3")
        os.makedirs(app_out3)
        env.update(DVDRIPPER_OPEN=long_disc, DVDRIPPER_OUT=app_out3, DVDRIPPER_PLEX_TITLE="", DVDRIPPER_PROFILE="bd-mkv-h264-hw",
                   DVDRIPPER_START="0", DVDRIPPER_END="110")
        env.pop("DVDRIPPER_PLEX_TITLE")
        p = subprocess.run([app], capture_output=True, text=True, env=env, timeout=600)
        pace = re.search(r"pace samples: (\[.*\])", p.stdout)
        speeds = re.findall(r"([\d.]+)× real time", pace.group(1)) if pace else []
        check("the speed readout reports a speed and a time left while a 1080p hardware encode runs", bool(speeds) and "left" in pace.group(1),
              pace.group(1)[:200] if pace else p.stdout[-200:])
        if speeds:
            print(f"       (hardware H.264 1080p on the synthetic disc: about {speeds[-1]}x real time)")
    else:
        print("app model: skipped (no DVDRipper binary found; build it with swift build)")

    print(f"\n{passed} passed, {len(failures)} failed")
    for f in failures:
        print("  FAILED:", f)
    if keep:
        print("kept", work)
    else:
        shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
