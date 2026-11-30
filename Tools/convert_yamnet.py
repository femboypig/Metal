"""Port the pinned Google AudioSet YAMNet checkpoint to Core ML FP16."""
import argparse
import hashlib
from pathlib import Path
import numpy as np
import h5py
import torch
import torch.nn.functional as F

WEIGHTS = "13c3308955bbfaef262f175ac9c40e47b134573a93984f009220dd7cc12a1744"
STRIDES = [2, 1, 2, 1, 2, 1, 2, 1, 1, 1, 1, 1, 2, 1]

def frontend():
    times = np.arange(400, dtype=np.float64)[None, :]
    freq = np.arange(257, dtype=np.float64)[:, None]
    angle = 2 * np.pi * freq * times / 512
    hann = 0.5 - 0.5 * np.cos(2 * np.pi * times / 400)
    kernels = np.vstack((np.cos(angle) * hann, np.sin(angle) * hann))
    def mel(hz):
        return 1127 * np.log1p(hz / 700)
    mel_scale = mel(np.arange(257) * 16000 / 512)[:, None]
    edges = np.linspace(mel(125), mel(7500), 66)[None, :]
    low, center, high = edges[:, :-2], edges[:, 1:-1], edges[:, 2:]
    matrix = np.maximum(0, np.minimum((mel_scale-low)/(center-low), (high-mel_scale)/(high-center)))
    matrix[0] = 0
    return torch.tensor(kernels[:, None], dtype=torch.float32), torch.tensor(matrix, dtype=torch.float32)

def convolution(h5, layer, field, stride):
    key = f"{layer}/{field}/{layer}/{field}/"
    depth = field == "depthwise_conv"
    data = h5[key + ("depthwise_kernel:0" if depth else "kernel:0")][:]
    w = data.transpose((2,3,0,1) if depth else (3,2,0,1))
    key = f"{layer}/{field}/bn/{layer}/{field}/bn/"
    gain = 1 / np.sqrt(h5[key+"moving_variance:0"][:] + .0001)
    bias = h5[key+"beta:0"][:] - h5[key+"moving_mean:0"][:] * gain
    kernel = w.shape[-1]
    pad = torch.nn.ZeroPad2d((0,1,0,1) if stride == 2 else (1,1,1,1)) if kernel == 3 else torch.nn.Identity()
    groups = len(bias) if depth else 1
    op = torch.nn.Conv2d(w.shape[1] * groups, w.shape[0], kernel, stride=stride, groups=groups)
    with torch.no_grad():
        op.weight.copy_(torch.from_numpy(w * gain[:, None, None, None]))
        op.bias.copy_(torch.from_numpy(bias))
    return [pad, op, torch.nn.ReLU()]

class Yamnet(torch.nn.Module):
    def __init__(self, checkpoint):
        super().__init__()
        if hashlib.sha256(checkpoint.read_bytes()).hexdigest() != WEIGHTS:
            raise ValueError("Unexpected Google YAMNet checkpoint")
        kernel, mel = frontend()
        self.register_buffer("stft", kernel)
        self.register_buffer("mel", mel)
        with h5py.File(checkpoint) as h5:
            ops = convolution(h5, "layer1", "conv", 2)
            for index, stride in enumerate(STRIDES[1:], start=2):
                ops += convolution(h5, f"layer{index}", "depthwise_conv", stride)
                ops += convolution(h5, f"layer{index}", "pointwise_conv", 1)
            self.mobile = torch.nn.Sequential(*ops)
            self.logits = torch.nn.Linear(1024, 521)
            with torch.no_grad():
                self.logits.weight.copy_(torch.from_numpy(h5["logits/logits/kernel:0"][:].T))
                self.logits.bias.copy_(torch.from_numpy(h5["logits/logits/bias:0"][:]))

    def forward(self, waveform):
        frames = F.conv1d(waveform.unsqueeze(1), self.stft, stride=160)
        real, imaginary = frames.split(257, dim=1)
        magnitude = (real.square() + imaginary.square()).sqrt()
        logmel = torch.log(magnitude.transpose(1, 2) @ self.mel + .001)
        return self.logits(self.mobile(logmel.unsqueeze(1)).mean(dim=(2,3))).sigmoid()

if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("checkpoint",type=Path)
    p.add_argument("output",type=Path)
    args=p.parse_args()
    import coremltools as ct
    torch.set_num_threads(2)
    torch.backends.nnpack.set_flags(False)
    core=Yamnet(args.checkpoint).eval()
    wave=torch.rand((1,15600))-.5
    traced=torch.jit.trace(core,wave)
    result=ct.convert(traced,inputs=[ct.TensorType(name="waveform",shape=(1,15600),dtype=np.float32)],
                      outputs=[ct.TensorType(name="scores",dtype=np.float32)],
                      minimum_deployment_target=ct.target.iOS16,compute_precision=ct.precision.FLOAT16,skip_model_load=True)
    result.license="Apache-2.0"
    result.author="Google YAMNet; Core ML port for Metal"
    result.save(str(args.output))
