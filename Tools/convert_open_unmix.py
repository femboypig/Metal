"""Convert SigSep’s pinned Open-Unmix HQ vocal spectrogram network."""
import argparse
import ast
import hashlib
from pathlib import Path
from typing import Optional
import numpy as np
import torch
from torch import nn, Tensor
from torch.nn import LSTM, BatchNorm1d, Linear, Parameter
import torch.nn.functional as F
import coremltools as ct

WEIGHTS = "b62c91cedbc7a066f1778ead5b5cecb377aa3a46a31af1cce7c5c8769339d083"
FRAMES = 192

def load(source, weights):
    src = source / "openunmix/model.py"
    definitions = ast.parse(src.read_text(), filename=str(src))
    core = next(item for item in definitions.body if isinstance(item, ast.ClassDef) and item.name == "OpenUnmix")
    namespace = globals().copy()
    exec(compile(ast.Module(body=[core], type_ignores=[]), str(src), "exec"), namespace)
    if hashlib.sha256(weights.read_bytes()).hexdigest() != WEIGHTS:
        raise ValueError("Unexpected Open-Unmix checkpoint")
    state = torch.load(weights, map_location="cpu", weights_only=True)
    max_bin = state["input_mean"].numel()
    model = namespace["OpenUnmix"](nb_bins=2049, nb_channels=2, hidden_size=512, max_bin=max_bin)
    assert float(state.pop("sample_rate")) == 44100
    for key in ("stft.window", "transform.0.window"):
        precision = state.pop(key)
        assert precision.numel() == 4096
    model.load_state_dict(state, strict=True)
    model.freeze()
    return model

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    torch.set_num_threads(2)
    model = load(args.source, args.checkpoint)
    example = torch.rand(1, 2, 2049, FRAMES)
    with torch.inference_mode():
        result = model(example)
        assert result.shape == example.shape and result.isfinite().all()
        print("PyTorch", result.shape, result.min().item(), result.max().item(), flush=True)
        graph = torch.jit.trace(model, example)
    output = ct.convert(graph, inputs=[ct.TensorType(name="mixture",shape=example.shape,dtype=np.float32)],
        outputs=[ct.TensorType(name="vocals",dtype=np.float32)],
        minimum_deployment_target=ct.target.iOS16, compute_precision=ct.precision.FLOAT16, skip_model_load=True)
    output.author = "SigSep Open-Unmix; Core ML conversion for Metal"
    output.license = "MIT"
    output.save(str(args.output))
