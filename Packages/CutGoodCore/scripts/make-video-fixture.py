#!/usr/bin/env python3
"""Local synthetic color/time fixtures + authored text. No speech/provider evidence.
Requires ffmpeg on PATH. Does not read user video or use a network service.
"""
import hashlib
import json
import math
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import wave

root = Path(sys.argv[1]).resolve()
root.mkdir(parents=True, exist_ok=True)
ffmpeg = shutil.which('ffmpeg')
if not ffmpeg:
    raise SystemExit('Video fixture tests require locally installed ffmpeg on PATH.')

def run(*args):
    subprocess.run([ffmpeg, '-hide_banner', '-loglevel', 'error', '-y', *map(str, args)], check=True)

width, height, fps = 320, 180, 30
colors = [(220, 30, 30), (30, 190, 30), (30, 30, 220), (220, 190, 30)]
raw = root / 'frames.rgb'
with raw.open('wb') as out:
    for frame in range(120):
        color = bytes(colors[frame // 30])
        pixels = bytearray(color * (width * height))
        # An asymmetric white upper-left marker and black lower-right marker
        # make rotation/reflection mistakes visible and machine-detectable.
        for y in range(10, 40):
            for x in range(10, 60):
                i = (y * width + x) * 3
                pixels[i:i+3] = b'\xff\xff\xff'
        for y in range(140, 170):
            for x in range(260, 310):
                i = (y * width + x) * 3
                pixels[i:i+3] = b'\x00\x00\x00'
        # Small time-position bar, away from center sample regions.
        for y in range(70, 110):
            for x in range(4 + frame * 2, 8 + frame * 2):
                i = (y * width + x) * 3
                pixels[i:i+3] = b'\xff\xff\xff'
        out.write(pixels)
with wave.open(str(root / 'tones.wav'), 'wb') as wav:
    wav.setnchannels(2); wav.setsampwidth(2); wav.setframerate(48000)
    for i in range(4 * 48000):
        second = i // 48000
        # Abrupt pitch changes align with the corresponding picture color.
        left = int(10000 * math.sin(2 * math.pi * (440 * (second + 1)) * i / 48000))
        right = int(10000 * math.sin(2 * math.pi * (660 * (second + 1)) * i / 48000))
        wav.writeframesraw(struct.pack('<hh', left, right))
run('-f', 'rawvideo', '-pixel_format', 'rgb24', '-video_size', '320x180', '-framerate', '30', '-i', raw,
    '-i', root / 'tones.wav', '-map', '0:v', '-map', '1:a', '-c:v', 'libx264', '-crf', '12', '-pix_fmt', 'yuv420p', '-g', '60', '-c:a', 'aac', '-b:a', '192k', root / 'landscape.mp4')
for angle in [90, 180, 270]:
    run('-display_rotation', angle, '-i', root / 'landscape.mp4', '-c', 'copy', root / f'rotated-{angle}.mov')
run('-i', root / 'landscape.mp4', '-an', '-c:v', 'copy', root / 'silent.mp4')
run('-i', root / 'tones.wav', '-af', 'atrim=duration=3.75', '-c:a', 'pcm_s16le', root / 'short-tones.wav')
run('-i', root / 'silent.mp4', '-itsoffset', '0.25', '-i', root / 'short-tones.wav', '-map', '0:v', '-map', '1:a', '-c', 'copy', root / 'offset-audio.mov')
for name in ['landscape.mp4', 'rotated-90.mov', 'silent.mp4', 'offset-audio.mov']:
    text = 'Red Green Blue Yellow'
    transcript = dict(schemaVersion='cutgood.engine.transcript.v1', transcriptId='authored-video-transcript', jobId='no-provider-job', assetId='authored-video-source', projectId='local-video-fixture',
        sourceSha256=hashlib.sha256((root / name).read_bytes()).hexdigest(), provider='authored-video-fixture', model='none', settings=dict(language='en', vocabulary=[]), text=text,
        transcriptSha256=hashlib.sha256(text.encode()).hexdigest(),
        words=[dict(id=f'color-{i}', text=word, sourceIndex=i, startUs=i*1000000, endUs=(i+1)*1000000, flags=['authored-fixture']) for i, word in enumerate(text.split())],
        timing=dict(unit='microseconds', origin='source-video-start', flags=['local-video-timeline']),
        provenance=dict(durationUs=4000000, testFixture=True, description='Authored color labels; no speech or recognition'), createdAt='2026-09-08T00:00:00Z')
    (root / f'{name}.transcript.json').write_text(json.dumps(transcript, indent=2) + '\n')
raw.unlink()
print(f'Generated local synthetic video/audio fixtures and authored transcripts: {root}')
