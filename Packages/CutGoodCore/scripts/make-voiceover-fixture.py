#!/usr/bin/env python3
"""Synthetic voiceover recordings with exact word times, for the voiceover tests (Phase 2).

There is no microphone on the Mac mini, so each word is spoken on its own with macOS `say`,
trimmed of its silence, and the words are joined with known silences: every word's start and end
in the file is known to the sample, and the transcript written beside each WAV says so, in the
app's transcript format (`cutgood.engine.transcript.v1`). No speech recognition or network.

Usage: make-voiceover-fixture.py [output folder]
The folder defaults to $CUTGOOD_VOICEOVER_FIXTURE_DIR, else /tmp/xcode-dd/findgood-spm/voiceover-fixtures
(never inside the repository). Writes:
  one-file.wav             (a) the script read once, with one false start and one repeated line
  part-1.wav, part-2.wav   (b) the same reading across two files
  stereo-44k.wav, .m4a     (c) (a) as 44.1 kHz stereo, lossless and AAC, for the drag-in path
  <name>.transcript.json   the exact transcript of each 48 kHz WAV
  script.md                the script
  fixtures.json            what each file holds, and the words a script cut should remove; written last
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import wave

RATE = 48_000
LEAD, WORD_GAP, LINE_GAP, FALSE_START_GAP, TAIL = 0.40, 0.15, 0.70, 0.50, 0.40
TRIM_LEVEL = 200  # about -44 dBFS: quieter samples at a word's ends are silence

SCRIPT = [
    'Airlines carried more passengers every year.',
    'Cheap fares changed who could fly.',
    'Then the jets got bigger.',
    'And the world got smaller.',
]
# (line, kind): 'line' reads a whole line; 'false' reads its first two words and stops.
READING_A = [(0, 'line'), (1, 'false'), (1, 'line'), (2, 'line'), (2, 'line'), (3, 'line')]
SPLIT_AFTER = 3  # part 1 is the first three reads, part 2 the rest

default = os.environ.get('CUTGOOD_VOICEOVER_FIXTURE_DIR') or '/tmp/xcode-dd/findgood-spm/voiceover-fixtures'
root = Path(sys.argv[1] if len(sys.argv) > 1 else default).resolve()
root.mkdir(parents=True, exist_ok=True)
work = root / 'words'
work.mkdir(exist_ok=True)
for tool in ['say', 'afconvert']:
    if not shutil.which(tool):
        raise SystemExit(f'Voiceover fixtures need macOS `{tool}`.')

voices = subprocess.run(['say', '-v', '?'], capture_output=True, text=True).stdout
voice = next((v for v in ['Samantha', 'Alex', 'Daniel'] if any(line.startswith(v + ' ') for line in voices.splitlines())), None)


def spoken(word):
    """One word as trimmed 48 kHz mono PCM16 frames (bytes), cached by word."""
    key = ''.join(c for c in word.lower() if c.isalnum())
    path = work / f'{key}.wav'
    if not path.exists():
        command = ['say', '-o', str(path), '--file-format=WAVE', '--data-format=LEI16@48000']
        if voice:
            command += ['-v', voice]
        subprocess.run(command + [key], check=True)
    with wave.open(str(path), 'rb') as w:
        assert (w.getnchannels(), w.getsampwidth(), w.getframerate()) == (1, 2, RATE), f'say wrote an unexpected format for {word}'
        data = w.readframes(w.getnframes())
    samples = memoryview(data).cast('h')
    loud = [i for i, s in enumerate(samples) if abs(s) >= TRIM_LEVEL]
    if not loud:
        raise SystemExit(f'say produced silence for {word!r}')
    return data[loud[0] * 2:(loud[-1] + 1) * 2]


def microseconds(frames):
    """`AudioService.microseconds(frames:sampleRate:)`."""
    return (frames // RATE) * 1_000_000 + ((frames % RATE) * 1_000_000 + RATE // 2) // RATE


def silence(seconds):
    return b'\x00\x00' * round(seconds * RATE)


def render(name, reads):
    """Write `<name>.wav` and `<name>.transcript.json`; return the words with their read."""
    audio = bytearray(silence(LEAD))
    words = []
    for n, (line, kind) in enumerate(reads):
        texts = SCRIPT[line].split()
        if kind == 'false':
            texts = texts[:2]
        for i, text in enumerate(texts):
            start = len(audio) // 2
            audio += spoken(text)
            words.append(dict(text=text, start=start, end=len(audio) // 2, read=n, line=line, kind=kind))
            if i < len(texts) - 1:
                audio += silence(WORD_GAP)
        if n < len(reads) - 1:
            audio += silence(FALSE_START_GAP if kind == 'false' else LINE_GAP)
    audio += silence(TAIL)
    path = root / f'{name}.wav'
    with wave.open(str(path), 'wb') as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(bytes(audio))
    frames = len(audio) // 2
    text = ' '.join(w['text'] for w in words)
    transcript = dict(
        schemaVersion='cutgood.engine.transcript.v1', transcriptId=f'authored-{name}', jobId='no-provider-job',
        assetId=f'authored-voiceover-{name}', projectId='local-voiceover-fixture',
        sourceSha256=hashlib.sha256(path.read_bytes()).hexdigest(), provider='authored-voiceover-fixture', model='macos-say',
        settings=dict(language='en', vocabulary=[]), text=text, transcriptSha256=hashlib.sha256(text.encode()).hexdigest(),
        words=[dict(id=f'w{i}', text=w['text'], sourceIndex=i, startUs=microseconds(w['start']), endUs=microseconds(w['end']),
                    type='word', flags=['authored-fixture']) for i, w in enumerate(words)],
        timing=dict(unit='microseconds', origin='source-audio-start', flags=['authored-fixture']),
        provenance=dict(durationUs=microseconds(frames), testFixture=True, voice=voice or 'default',
                        description='Each word spoken separately with macOS say and joined with known silences; times are exact'),
        createdAt='2026-09-30T00:00:00Z')
    (root / f'{name}.transcript.json').write_text(json.dumps(transcript, indent=2) + '\n')
    for i, w in enumerate(words):
        w['id'] = f'w{i}'
    return dict(file=path.name, frames=frames, durationUs=microseconds(frames), words=words)


def expected_cut(words):
    """A false start, and every read of a line before its last."""
    last = {}
    for w in words:
        if w['kind'] == 'line':
            last[w['line']] = w['read']
    return [w['id'] for w in words if w['kind'] == 'false' or w['read'] != last[w['line']]]


one = render('one-file', READING_A)
part1 = render('part-1', READING_A[:SPLIT_AFTER])
part2 = render('part-2', READING_A[SPLIT_AFTER:])
subprocess.run(['afconvert', '-f', 'WAVE', '-d', 'LEI16@44100', '-c', '2', str(root / 'one-file.wav'), str(root / 'stereo-44k.wav')], check=True)
subprocess.run(['afconvert', '-f', 'm4af', '-d', 'aac', '-b', '128000', str(root / 'stereo-44k.wav'), str(root / 'stereo-44k.m4a')], check=True)
(root / 'script.md').write_text('\n\n'.join(SCRIPT) + '\n')
shutil.rmtree(work)

summary = dict(
    script=SCRIPT, voice=voice or 'default', sampleRate=RATE,
    silences=dict(lead=LEAD, word=WORD_GAP, line=LINE_GAP, falseStart=FALSE_START_GAP, tail=TAIL),
    files={
        'one-file.wav': dict(frames=one['frames'], durationUs=one['durationUs'], expectedCut=expected_cut(one['words'])),
        'part-1.wav': dict(frames=part1['frames'], durationUs=part1['durationUs'], expectedCut=expected_cut(part1['words'])),
        'part-2.wav': dict(frames=part2['frames'], durationUs=part2['durationUs'], expectedCut=expected_cut(part2['words'])),
        'stereo-44k.wav': dict(sampleRate=44_100, channels=2, madeFrom='one-file.wav'),
        'stereo-44k.m4a': dict(sampleRate=44_100, channels=2, codec='aac', madeFrom='stereo-44k.wav'),
    })
(root / 'fixtures.json').write_text(json.dumps(summary, indent=2) + '\n')
print(f'Generated voiceover fixtures with exact word times: {root}')
