"""Clearframe for Windows. Local files only, with FFmpeg on PATH."""
import json
import os
from pathlib import Path
from queue import Empty, Queue
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
import tkinter as tk
from tkinter import filedialog, messagebox

FILTER = (
    "zscale=transfer=linear:npl=100,format=gbrpf32le,"
    "zscale=primaries=bt709,tonemap=tonemap=mobius:desat=2:peak=10,"
    "zscale=transfer=bt709:matrix=bt709:range=limited:dither=error_diffusion,"
    "format=yuv420p"
)


def run(tool, *args):
    executable = shutil.which(tool)
    if not executable:
        raise ValueError("Install FFmpeg with winget install -e --id Gyan.FFmpeg and restart Clearframe.")
    result = subprocess.run(
        [executable, "-v", "error", "-protocol_whitelist", "file", *args],
        stdin=subprocess.DEVNULL, capture_output=True, encoding="utf-8", errors="replace",
        creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
    )
    if result.returncode:
        raise ValueError(result.stderr.strip()[-350:] or f"{tool} failed")
    return result.stdout


def probe(path):
    data = json.loads(run("ffprobe", "-of", "json", "-show_streams", "-show_format", path))
    streams = data.get("streams", [])
    video = next((s for s in streams if s["codec_type"] == "video"), None)
    if not video:
        raise ValueError("No video track")
    audio = any(s["codec_type"] == "audio" for s in streams)
    return video, audio, float(data["format"].get("duration", 0))


def convert(source, folder):
    video, audio, duration = probe(source)
    if video.get("color_transfer") not in ("arib-std-b67", "smpte2084"):
        raise ValueError("Skipped · no HLG or PQ tag")
    if any(s.get("dv_profile") == 5 for s in video.get("side_data_list", [])):
        raise ValueError("Skipped · Dolby Vision profile 5 is unsupported")
    with TemporaryDirectory(dir=folder) as temp:
        output = Path(temp) / "output.mp4"
        run("ffmpeg", "-nostdin", "-xerror", "-i", source, "-map", "0:v:0",
            "-map", "0:a:0?", "-map_metadata", "-1", "-vf", FILTER,
            "-c:v", "libx264", "-crf", "17", "-preset", "fast",
            "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
            "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", output)
        stream, sound, length = probe(output)
        if (stream.get("codec_name") != "h264" or stream.get("color_transfer") != "bt709"
                or length <= 0 or abs(length - duration) > 0.25 or (audio and not sound)):
            raise ValueError("Failed video, duration or audio check")
        number = 1
        while True:
            suffix = "" if number == 1 else f" {number}"
            target = folder / f"{source.stem} SDR{suffix}.mp4"
            # Windows rename refuses an existing destination, even in a race.
            try:
                output.rename(target)
                return target.name
            except FileExistsError:
                number += 1


class App:
    def __init__(self, root):
        self.root = root
        self.files = {}
        self.saved = set()
        self.events = Queue()
        self.busy = False
        root.title("Clearframe")
        root.geometry("740x490")
        root.configure(bg="#f4f7f8")
        root.protocol("WM_DELETE_WINDOW", self.close)
        tk.Label(root, text="Clearframe", font=("Segoe UI", 24, "bold"),
                 bg="#f4f7f8", fg="#122e36").pack(anchor="w", padx=24, pady=(22, 2))
        tk.Label(root, text="HDR to SDR   /   MP4     •     Local processing     •     Originals stay intact",
                 bg="#f4f7f8", fg="#365960").pack(anchor="w", padx=24)
        bar = tk.Frame(root, bg="#f4f7f8")
        bar.pack(fill="x", padx=24, pady=18)
        for title, action in [("Add videos…", self.choose), ("Remove selected", self.remove),
                              ("Clear all", self.clear)]:
            tk.Button(bar, text=title, command=action, padx=10, pady=5).pack(side="left", padx=(0, 6))
        self.button = tk.Button(bar, text="Convert…", command=self.start, bg="#00695f",
                                fg="white", padx=16, pady=5, state="disabled")
        self.button.pack(side="right")
        self.status = tk.Label(root, text="Select multiple videos with Ctrl or Shift.",
                               bg="#f4f7f8", fg="#24474d", wraplength=680)
        self.status.pack(side="bottom", padx=24, pady=16)
        self.rows = tk.Listbox(root, selectmode="extended", font=("Segoe UI", 11),
                               borderwidth=0, highlightthickness=0, activestyle="none")
        self.rows.pack(fill="both", expand=True, padx=24)

    def close(self):
        if self.busy:
            messagebox.showerror("Clearframe", "Wait for conversion to finish before closing.")
        else:
            self.root.destroy()

    def refresh(self):
        self.rows.delete(0, "end")
        for path, result in self.files.items():
            self.rows.insert("end", f"  {path.name}    ·    {result}")
        count = len(self.files) - len(self.saved)
        self.button.configure(text=f"Convert ({count})…", state="normal" if count and not self.busy else "disabled")

    def choose(self):
        if not self.busy:
            self.add(filedialog.askopenfilenames(filetypes=[("Videos", "*.mov *.mp4 *.m4v")]))

    def add(self, paths):
        for name in paths:
            self.files.setdefault(Path(name), "Ready")
        self.refresh()
        self.status.configure(text=f"{len(self.files)} in queue. Add more or choose Convert.")

    def remove(self):
        if self.busy:
            return
        paths = list(self.files)
        for index in self.rows.curselection():
            path = paths[index]
            del self.files[path]
            self.saved.discard(path)
        self.add([])

    def clear(self):
        if not self.busy:
            self.files.clear()
            self.saved.clear()
            self.add([])

    def start(self):
        if self.busy:
            return
        folder = filedialog.askdirectory(title="Save SDR copies here")
        if folder:
            self.begin(Path(folder))

    def begin(self, folder):
        batch = [p for p in self.files if p not in self.saved]
        self.busy = True
        self.refresh()
        Thread(target=self.worker, args=(batch, folder)).start()
        self.poll()

    def worker(self, batch, folder):
        try:
            for path in batch:
                self.events.put((path, "Converting…", False))
                try:
                    name = convert(path, folder)
                    self.events.put((path, f"Saved {name}", True))
                except (ValueError, OSError, KeyError, TypeError) as exc:
                    self.events.put((path, str(exc), False))
        finally:
            self.events.put(None)

    def poll(self):
        try:
            while True:
                event = self.events.get_nowait()
                if event is None:
                    self.busy = False
                    self.refresh()
                    self.status.configure(text=f"{len(self.saved)} saved · {len(self.files)-len(self.saved)} remaining")
                    return
                path, result, saved = event
                self.files[path] = result
                if saved:
                    self.saved.add(path)
                self.status.configure(text=f"{path.name} · {result}")
                self.refresh()
        except Empty:
            self.root.after(100, self.poll)


if __name__ == "__main__":
    App(tk.Tk()).root.mainloop()
