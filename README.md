# Clearframe

Make SDR copies of HDR videos for players and editors that show washed-out color. Pick multiple clips, review the queue, then choose an output folder. All conversion happens locally. No account, analytics or upload. Choose a folder outside cloud sync for private footage.

[Downloads and release notes](https://github.com/djdamienford-arch/clearframe/releases)

## Mac

On Apple silicon, unzip and open Clearframe. Drop MOV, MP4 or M4V files into the window or use Choose videos. Click Add videos to include another folder’s clips. Choose Convert and a destination. The app uses the macOS avconvert utility. Tested on macOS 26. The local signature is ad hoc and the download is not notarized. macOS may block it. You can also build from source with Xcode installed.

## Windows

On 64-bit Windows install the full FFmpeg build once from a terminal, then restart your session so both ffmpeg and ffprobe are on PATH.

    winget install -e --id Gyan.FFmpeg

Open Clearframe.exe. The executable is unsigned and Windows may warn you. Choose Add videos and use Ctrl or Shift to select several clips. Repeat to add more, then choose Convert. The Windows build uses FFmpeg separately and does not redistribute it.

## What to expect

Test one clip in your target player first. Keep the originals for editing. Clearframe re-encodes to H.264 MP4 with Rec. 709 color. It skips files without HLG or PQ transfer tags. It targets compatible HDR base layers, including those in many phone recordings. It does not implement Dolby Vision dynamic metadata processing. Profile 5, log footage, damaged media and missing tags are outside its scope. The Mac and Windows tone maps can look different. Extra tracks and metadata may be lost. Windows uses the first video and first optional audio stream. A numbered filename protects earlier exports.

## Build and test

From the repository root on Mac, run these commands in Terminal.

    mkdir -p Clearframe.app/Contents/MacOS
    cp Info.plist Clearframe.app/Contents/
    swiftc -parse-as-library -swift-version 6 -O Clearframe.swift -o Clearframe.app/Contents/MacOS/Clearframe
    codesign --force --sign - Clearframe.app
    open Clearframe.app

For the Mac integration check, provide an existing destination directory followed by four distinct test files in the order below. The last file is deliberately unreadable.

    swiftc -parse-as-library -swift-version 6 -D CHECK Clearframe.swift -o check
    ./check output hlg.mov pq.mp4 sdr.mp4 broken.mov

On Windows use Python 3.12 with Tk and the FFmpeg installation above.

    python test_windows.py
    python -m pip install pyinstaller==6.22.3
    python -m PyInstaller --onefile --windowed --name Clearframe clearframe_windows.py

The test generates synthetic clips in a temporary folder, exercises the queue and checks SDR output and audio. The executable appears in dist.
