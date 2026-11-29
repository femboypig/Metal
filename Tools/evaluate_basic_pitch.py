"""Evaluate Metal's streaming note decoder using the original ONNX outputs."""
import argparse
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import numpy as np
import onnxruntime as ort

RATE, HOP, INPUT = 22_050, 256, 43_844
CONTEXT = 15 * HOP
ADVANCE = INPUT - 2 * CONTEXT


def decode(session, audio):
    notes = []
    padded = np.pad(audio, (CONTEXT, INPUT))
    for start in range(0, len(audio), ADVANCE):
        end = min(len(audio), start + ADVANCE)
        wave = padded[start:start + INPUT][None, :, None]
        onsets, activations, _ = session.run(None, {session.get_inputs()[0].name: wave})
        onsets, activations = onsets[0], activations[0]
        limit = min(157, 15 + (end - start + HOP - 1) // HOP)
        tails = {note[2]: note for note in notes if note[1] == start and note[3]}
        for pitch in range(88):
            first = None
            def finish(frame, continues=False):
                if first is None or (frame - first < 5 and first != 15 and not continues):
                    return
                a = start + (first - 15) * HOP
                b = end if continues else min(end, start + (frame - 15) * HOP)
                if b <= a:
                    return
                if a == start and pitch + 21 in tails:
                    previous = tails.pop(pitch + 21)
                    previous[1] = b
                    previous[3] = continues
                else:
                    notes.append([a, b, pitch + 21, continues])
            if not (activations[15:limit, pitch] >= .30).any():
                continue
            for frame in range(15, limit):
                value, onset = activations[frame, pitch], onsets[frame, pitch]
                if value < .30:
                    finish(frame)
                    first = None
                    continue
                if onset >= .5 and onset >= onsets[frame - 1, pitch] and onset > onsets[frame + 1, pitch]:
                    if first is not None and frame - first >= 5:
                        finish(frame)
                        first = None
                if first is None:
                    first = frame
            finish(limit, end - start >= ADVANCE)
    return [(start / RATE, end / RATE, midi) for start, end, midi, _ in notes]


def measured(reference, estimated, offset):
    adjacency = []
    for start, end, pitch in estimated:
        adjacency.append([i for i, (a, b, p) in enumerate(reference)
            if abs(pitch - p) <= .5 and abs(start - a) <= .05
            and (not offset or abs(end - b) <= max(.05, .2 * (b - a)))])
    match = {}
    def visit(index, seen):
        for key in adjacency[index]:
            if key in seen:
                continue
            seen.add(key)
            if key not in match or visit(match[key], seen):
                match[key] = index
                return True
        return False
    true = sum(visit(index, set()) for index in range(len(estimated)))
    return 2 * true / max(1, len(estimated) + len(reference))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("onnx", type=Path)
    parser.add_argument("vocadito_zip", type=Path)
    args = parser.parse_args()
    settings = ort.SessionOptions()
    settings.intra_op_num_threads = 2
    session = ort.InferenceSession(str(args.onnx), sess_options=settings, providers=["CPUExecutionProvider"])
    per_track = []
    with ZipFile(args.vocadito_zip) as archive, TemporaryDirectory() as folder:
        for track in range(1, 41):
            name = f"vocadito_{track}"
            wav = Path(folder) / "track.wav"
            wav.write_bytes(archive.read(f"Audio/{name}.wav"))
            wave = subprocess.check_output(["ffmpeg", "-v", "error", "-i", wav, "-ar", str(RATE),
                "-ac", "1", "-f", "f32le", "-"])
            output = decode(session, np.frombuffer(wave, dtype="<f4"))
            scores = []
            for annotator in (1, 2):
                with archive.open(f"Annotations/Notes/{name}_notesA{annotator}.csv") as csv:
                    notes = np.loadtxt(csv, delimiter=",", ndmin=2)
                reference = [(a, a + d, 69 + 12 * np.log2(f / 440)) for a, f, d in notes if f > 0]
                scores.append([measured(reference, output, offsets) for offsets in (False, True)])
            per_track.append(scores)
    f1 = np.mean(per_track, axis=0)
    print(f"Vocadito 40 tracks, mean across both annotators: onset F1 {f1[:, 0].mean():.3f}, onset+offset F1 {f1[:, 1].mean():.3f}")
    print(f"Per annotator (onset, onset+offset): {f1.tolist()}")


if __name__ == "__main__":
    main()
