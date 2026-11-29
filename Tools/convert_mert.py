"""Export the official MERT-v1-95M checkpoint for offline Metal inference.

Use Python 3.11, torch 2.7.1, transformers 4.38.2, coremltools 8.3.
Pass a local snapshot of m-a-p/MERT-v1-95M at REVISION.
"""
import argparse
import os
import hashlib
import json
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from transformers import AutoConfig, AutoModel

REVISION = "12af15fef9d0ac838c3f475bfbbf26d2060dd4f5"
SAMPLES = 72_000
CHECKPOINT_SHA256 = "a2b8b747f72c06e0595aeae41ae5473f4364938c6b39b2c58be38c48e6bd3fcd"


class MusicEncoder(torch.nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, waveform):
        states = self.model(waveform, output_hidden_states=True).hidden_states
        return torch.cat((states[6].mean(dim=1), states[12].mean(dim=1)), dim=1)


def waveform(index):
    samples = np.arange(SAMPLES, dtype=np.int64)
    t = samples / 24_000
    x = np.sin(2 * np.pi * (90 + index * 29) * t)
    x += 0.45 * np.sin(2 * np.pi * (370 + index * 103) * t)
    x *= 0.7 + 0.3 * np.sin(2 * np.pi * (2 + index) * t)
    x += ((samples * 48271 + index * 71) % 65521 / 65521 - 0.5) * 0.24
    x = x.astype(np.float32).astype(np.float64)
    return torch.tensor((x - x.mean()) / np.sqrt(x.var() + 1e-7), dtype=torch.float32).reshape(1, -1)


def load_encoder(snapshot):
    with (snapshot / "pytorch_model.bin").open("rb") as checkpoint:
        if hashlib.file_digest(checkpoint, "sha256").hexdigest() != CHECKPOINT_SHA256:
            raise ValueError("The MERT checkpoint does not match the pinned upstream revision")
    os.environ["TORCH_FORCE_WEIGHTS_ONLY_LOAD"] = "1"
    torch.set_num_threads(4)
    config = AutoConfig.from_pretrained(snapshot, trust_remote_code=True, local_files_only=True)
    model = AutoModel.from_config(config, trust_remote_code=True)
    weights = torch.load(snapshot / "pytorch_model.bin", weights_only=True, map_location="cpu")
    prefix = "encoder.pos_conv_embed.conv."
    # The upstream checkpoint uses the legacy weight_norm parameter names.
    # Transformers 4.38 uses torch's equivalent parametrization representation.
    gain = weights.pop(prefix + "weight_g")
    direction = weights.pop(prefix + "weight_v")
    weights[prefix + "parametrizations.weight.original0"] = gain
    weights[prefix + "parametrizations.weight.original1"] = direction
    model.load_state_dict(weights, strict=True)
    positional = model.encoder.pos_conv_embed.conv
    torch.testing.assert_close(positional.weight, torch._weight_norm(direction, gain, 2))
    torch.nn.utils.parametrize.remove_parametrizations(positional, "weight", leave_parametrized=True)
    del weights
    return MusicEncoder(model).eval()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("snapshot", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--fp16", action="store_true")
    parser.add_argument("--reference", type=Path)
    parser.add_argument("--fp16-baseline", type=Path)
    arguments = parser.parse_args()
    encoder = load_encoder(arguments.snapshot)
    with torch.no_grad():
        traced = torch.jit.trace(encoder, waveform(0))
        # Weight normalization is constant at inference. Freezing materializes
        # the positional convolution weights before passing the graph to Core ML.
        traced = torch.jit.freeze(traced)
        for index in range(4):
            torch.testing.assert_close(traced(waveform(index)), encoder(waveform(index)))
        if arguments.reference:
            arguments.reference.write_text(json.dumps([
                dict(index=index, embedding=encoder(waveform(index)).flatten().tolist())
                for index in range(4)
            ]))
    converted = ct.convert(
        traced, inputs=[ct.TensorType(name="waveform", shape=(1, SAMPLES), dtype=np.float32)],
        outputs=[ct.TensorType(name="embedding", dtype=np.float32)], convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS16, compute_precision=ct.precision.FLOAT16,
        skip_model_load=True,
    )
    if arguments.fp16_baseline:
        converted.save(str(arguments.fp16_baseline))
    if not arguments.fp16:
        from coremltools.optimize.coreml import (
            OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights,
        )
        converted = linear_quantize_weights(converted, OptimizationConfig(
            global_config=OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8"),
        ))
    converted.author = "Music Audio Pre-training (M-A-P), converted for Metal"
    converted.license = "CC BY-NC 4.0"
    converted.short_description = "MERT-v1-95M, mean-pooled layers 6 and 12"
    converted.user_defined_metadata["upstreamRevision"] = REVISION
    converted.user_defined_metadata["weightPrecision"] = "fp16" if arguments.fp16 else "int8"
    converted.save(str(arguments.output))


if __name__ == "__main__":
    main()
