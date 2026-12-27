# Converts PupuJEPA Small (spellbrush/PupuJEPA, MIT), which hears what a song sounds like, for the app, checks it against
# PyTorch and packs it. Run it through `make traits-model CKPT=model.safetensors`.
#
# The network reads 10.24 seconds of music as a log-mel spectrogram, 1024 frames of 128 bands, which SongListener.swift
# computes, and writes 384 numbers: the averages of the features of its layers 9 to 12 over time and over the bands.
# Only the teacher encoder of the published file is used. Its settings file asks for normalised queries and keys, but
# the weights have none.
#
# BITS sets how many bits each weight keeps: 16, 8 or 4.
import hashlib
import math
import pathlib
import shutil
import subprocess
import sys

import coremltools as ct
import coremltools.optimize.coreml as cto
import numpy as np
import torch
import torch.nn.functional as F
from safetensors.torch import load_file

FRAMES, BANDS, PATCH, DIM, HEADS, DEPTH, KEPT = 1024, 128, (4, 16), 384, 6, 12, 4
GRID = (FRAMES // PATCH[0], BANDS // PATCH[1])
checkpoint, out, bits = sys.argv[1], pathlib.Path(sys.argv[2]), int(sys.argv[3]) if len(sys.argv) > 3 else 8

weights = {k.removeprefix("module."): v.float() for k, v in load_file(checkpoint).items()}


def positions():
    """Rotary positions of the patches over time and frequency, as timm's `pixel` grid counts them."""
    bands = 2 ** torch.linspace(0, math.log2(224) - 1, DIM // HEADS // 4) * math.pi
    angles = [torch.linspace(-1, 1, n)[:, None] * bands for n in GRID]
    time = angles[0][:, None].expand(-1, GRID[1], -1)
    frequency = angles[1][None].expand(GRID[0], -1, -1)
    return torch.cat([time, frequency], -1).reshape(-1, DIM // HEADS // 2).repeat_interleave(2, -1)


class Block(torch.nn.Module):
    def __init__(self, name):
        super().__init__()
        for part in ("norm1", "attn.qkv", "attn.proj", "norm2", "mlp.fc1", "mlp.fc2"):
            key = part.replace(".", "_")
            self.register_buffer(key + "_w", weights[f"{name}.{part}.weight"])
            self.register_buffer(key + "_b", weights[f"{name}.{part}.bias"])

    def forward(self, x, sin, cos):
        y = F.layer_norm(x, (DIM,), self.norm1_w, self.norm1_b, 1e-5)
        q, k, v = F.linear(y, self.attn_qkv_w, self.attn_qkv_b).reshape(1, -1, 3, HEADS, DIM // HEADS).permute(2, 0, 3, 1, 4).unbind(0)

        def turn(a):
            return a * cos + torch.stack([-a[..., 1::2], a[..., ::2]], -1).reshape(1, HEADS, -1, DIM // HEADS) * sin

        y = F.scaled_dot_product_attention(turn(q), turn(k), v).transpose(1, 2).reshape(1, -1, DIM)
        x = x + F.linear(y, self.attn_proj_w, self.attn_proj_b)
        y = F.linear(F.layer_norm(x, (DIM,), self.norm2_w, self.norm2_b, 1e-5), self.mlp_fc1_w, self.mlp_fc1_b)
        gate, value = y.chunk(2, -1)
        return x + F.linear(F.silu(gate) * value, self.mlp_fc2_w, self.mlp_fc2_b)


class Listener(torch.nn.Module):
    def __init__(self):
        super().__init__()
        self.register_buffer("patch_w", weights["patch_embed.proj.weight"])
        self.register_buffer("patch_b", weights["patch_embed.proj.bias"])
        self.register_buffer("norm_w", weights["patch_embed.norm_layer.weight"])
        self.register_buffer("norm_b", weights["patch_embed.norm_layer.bias"])
        self.blocks = torch.nn.ModuleList(Block(f"teacher.blocks.{i}") for i in range(DEPTH))
        angles = positions()
        self.register_buffer("sin", angles.sin())
        self.register_buffer("cos", angles.cos())

    def forward(self, mel):
        x = F.conv2d(mel, self.patch_w, self.patch_b, stride=PATCH).permute(0, 2, 3, 1).reshape(1, -1, DIM)
        x = F.layer_norm(x, (DIM,), self.norm_w, self.norm_b, 1e-5)
        total = 0
        for i, block in enumerate(self.blocks):
            x = block(x, self.sin, self.cos)
            if i >= DEPTH - KEPT:
                total = total + x / KEPT
        return total.mean(1)


net = Listener().eval()
example = torch.randn(1, 1, FRAMES, BANDS)
with torch.inference_mode():
    traced = torch.jit.trace(net, example)
model = ct.convert(traced, inputs=[ct.TensorType("mel", example.shape, np.float32)], outputs=[ct.TensorType("sound", dtype=np.float32)],
                   convert_to="mlprogram", minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16,
                   compute_units=ct.ComputeUnit.CPU_AND_GPU)
if bits == 8:
    model = cto.linear_quantize_weights(model, cto.OptimizationConfig(cto.OpLinearQuantizerConfig(mode="linear_symmetric", granularity="per_channel")))
elif bits < 8:
    model = cto.palettize_weights(model, cto.OptimizationConfig(cto.OpPalettizerConfig(nbits=bits, granularity="per_grouped_channel", group_size=16)))
model.short_description = "PupuJEPA Small, the teacher encoder"
model.author, model.license = "Spellbrush", "MIT"
folder = out / "SongSound"
shutil.rmtree(folder, ignore_errors=True)
folder.mkdir(parents=True)
model.save(str(folder / "SongSound.mlpackage"))
(folder / "NOTICE.txt").write_text("""PupuJEPA Small, from https://huggingface.co/spellbrush/PupuJEPA and https://github.com/sizigi/PupuM2D

Changes: the teacher encoder alone, converted to Core ML with 8-bit weights, which writes the mean of the features of its
last four layers.

MIT License

Copyright (c) 2026 PupuM2D contributors

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
""")
archive = out / "SongSound.zip"
archive.unlink(missing_ok=True)
subprocess.run(["/usr/bin/ditto", "-c", "-k", "--keepParent", "--norsrc", str(folder), str(archive)], check=True)
print(archive, archive.stat().st_size, "bytes, SHA-256", hashlib.sha256(archive.read_bytes()).hexdigest())

# How far the packed model is from PyTorch on real songs, when a file of reference spectrograms is given.
if len(sys.argv) > 4:
    reference = np.load(sys.argv[4])
    for i in range(0, len(reference["mel"]), 6):
        mel = reference["mel"][i:i + 1]
        with torch.inference_mode():
            ours = net(torch.from_numpy(mel)).numpy()[0]
        packed = model.predict({"mel": mel})["sound"][0]
        cosine = lambda a, b: float(a @ b / np.linalg.norm(a) / np.linalg.norm(b))
        print(i, "script against the published code", round(cosine(ours, reference["e1"][i].reshape(GRID[1], DIM).mean(0)), 6), "packed against the script", round(cosine(packed, ours), 6))
