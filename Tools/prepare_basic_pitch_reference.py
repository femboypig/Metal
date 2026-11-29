"""Prepare Core ML parity fixtures from Spotify's pinned ONNX model and vocadito clips."""
import argparse
import json
from pathlib import Path
import subprocess

import numpy as np
import onnxruntime as ort

parser = argparse.ArgumentParser()
parser.add_argument("checkout", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
session = ort.InferenceSession(str(args.checkout / "basic_pitch/saved_models/icassp_2022/nmp.onnx"),
                               providers=["CPUExecutionProvider"])
for track in ("vocadito_10", "vocadito_14"):
    wav = args.output / (track + ".wav")
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-i", args.checkout / "tests/resources" / (track + ".wav"),
                    "-t", "2", "-ar", "22050", "-ac", "1", "-c:a", "pcm_s16le", wav], check=True)
    pcm = subprocess.check_output(["ffmpeg", "-v", "error", "-i", wav, "-f", "f32le", "-"])
    samples = np.frombuffer(pcm, dtype="<f4")[None, :43_844, None]
    attack, note, _ = session.run(None, {session.get_inputs()[0].name: samples})
    rng = np.random.default_rng(117)
    values = {}
    for name, result in (("notes", note.flatten()), ("onsets", attack.flatten())):
        indices = np.unique(np.r_[np.argsort(result)[-48:], rng.choice(result.size, 96, replace=False)])
        values[name] = {int(i): float(result[i]) for i in indices}
    (args.output / (track + ".json")).write_text(json.dumps(values, separators=(",", ":")) + "\n")
