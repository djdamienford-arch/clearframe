"""Exercise the Windows UI queue and media pipeline with generated clips."""
from clearframe_windows import App, Path, TemporaryDirectory, probe, run, tk

with TemporaryDirectory() as tmp:
    folder = Path(tmp)
    clips = []
    for transfer, code in (("arib-std-b67", 18), ("smpte2084", 16), ("bt709", 1)):
        path = folder / f"Été {transfer}.mp4"
        run("ffmpeg", "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30",
            "-f", "lavfi", "-i", "sine", "-t", "1", "-pix_fmt", "yuv420p10le",
            "-c:v", "libx265", "-tag:v", "hvc1", "-x265-params",
            f"colorprim=9:transfer={code}:colormatrix=9",
            "-color_trc", transfer, "-color_primaries", "bt2020", "-colorspace", "bt2020nc",
            "-c:a", "aac", path)
        assert probe(path)[0]["color_transfer"] == transfer
        clips.append(path)
    bad = folder / "bad.mov"
    bad.write_bytes(b"invalid")
    existing = folder / "Été arib-std-b67 SDR.mp4"
    existing.write_bytes(b"keep")
    root = tk.Tk()
    app = App(root)
    app.add([bad, *clips])
    app.add(clips)
    assert len(app.files) == 4
    app.rows.selection_set(0)
    app.remove()
    assert len(app.files) == 3
    app.add([bad])
    app.begin(folder)
    while app.busy:
        root.update()
    print(app.files)
    assert app.saved == set(clips[:2])
    assert existing.read_bytes() == b"keep"
    for name in ("Été arib-std-b67 SDR 2.mp4", "Été smpte2084 SDR.mp4"):
        video, audio, duration = probe(folder / name)
        print(name, video["duration"], video["nb_frames"], duration, audio)
        assert video["color_transfer"] == "bt709" and audio
        # Container duration includes AAC padding. Require all 30 video frames.
        assert int(video["nb_frames"]) == 30 and float(video["duration"]) == 1
        assert abs(duration - 1) < 0.05
    app.clear()
    assert not app.files
    root.destroy()
    print("PASS Windows queue, repeat, remove, HDR conversions, SDR skip, bad input, collision, audio")
