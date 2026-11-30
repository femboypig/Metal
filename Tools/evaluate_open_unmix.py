"""Evaluate bounded Open-Unmix windows against the MUSDB18-7 test stems."""
import argparse
from pathlib import Path
import json
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import numpy as np
import torch

from convert_open_unmix import FRAMES, load

FFT, HOP = 4096, 1024
LENGTH = (FRAMES - 1) * HOP
RATE = 44100
WINDOW = torch.hann_window(FFT)

def stream(path, index):
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(path), "-map", f"0:a:{index}",
                                  "-ar", str(RATE), "-ac", "2", "-f", "f32le", "-"])
    values = np.frombuffer(raw, dtype="<f4").reshape(-1, 2).copy()
    length = min(len(values), LENGTH)
    return torch.from_numpy(values[:length].T), length

def separation(model, pcm):
    mix = torch.stft(pcm, FFT, HOP, window=WINDOW, return_complex=True)
    magnitude = mix.abs()
    output = model(magnitude[None])[0]
    mask = (output / magnitude.clamp_min(1e-7)).clamp(0,1)
    return torch.istft(mix * mask, FFT, HOP, window=WINDOW, length=pcm.shape[-1])

def sidr(target, signal):
    target = target.flatten().double()
    signal = signal.flatten().double()
    target -= target.mean()
    signal -= signal.mean()
    projection = (signal @ target) * target / (target @ target).clamp_min(1e-8)
    error = signal - projection
    return float(10 * torch.log10(((projection @ projection)+1e-8)/((error @ error)+1e-8)))

def energy(mixture, signal):
    return float((signal.square().mean()/mixture.square().mean().clamp_min(1e-10)).clamp(0,1))

def dynamics(signal):
    mono = signal.square().mean(dim=0)
    chunks = [20 * torch.log10(chunk.mean().sqrt().clamp_min(1e-8)) for chunk in mono.split(4410) if chunk.numel()>2200]
    values = torch.stack(chunks)
    return float(torch.quantile(values,.9) - torch.quantile(values,.1))

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("corpus", type=Path)
    parser.add_argument("report", type=Path)
    args = parser.parse_args()
    torch.set_num_threads(2)
    model = load(args.source, args.checkpoint)
    results=[]
    with ZipFile(args.corpus) as replay, TemporaryDirectory() as folder, torch.inference_mode():
        names=[n for n in replay.namelist() if n.endswith(".stem.mp4") and "/test/" in "/"+n]
        print("test excerpts",len(names),flush=True)
        for name in names:
            clip=Path(folder)/"input.stem.mp4"
            clip.write_bytes(replay.read(name))
            try:
                mix,t=stream(clip,0)
                voice,n=stream(clip,4)
            except subprocess.CalledProcessError:
                continue
            if min(t,n)<LENGTH or voice.square().mean()<1e-7:
                continue
            vocals=separation(model,mix)
            edge=2*HOP
            mix,voice,vocals=[x[:,edge:-edge] for x in (mix,voice,vocals)]
            initial,estimate=sidr(voice,mix),sidr(voice,vocals)
            results.append((initial,estimate,estimate-initial,
                            abs(energy(mix,vocals)-energy(mix,voice)),
                            abs(dynamics(vocals)-dynamics(voice))))
    assert len(results)>=35
    a=np.array(results)
    labels=("no_separation_si_sdr_dB", "estimate_si_sdr_dB", "improvement_si_sdr_dB",
            "fraction_absolute_error", "dynamic_range_absolute_error_dB")
    report=dict(recordings=len(a),medians=dict(zip(labels,np.median(a,axis=0))),
                means=dict(zip(labels,a.mean(axis=0))),
                data="MUSDB18-7 official test partition, first 4.43 seconds, excludes tracks with virtually silent vocal stems")
    args.report.write_text(json.dumps(report,indent=2)+"\n")
    print(json.dumps(report,indent=2))
if __name__=="__main__":
    main()
