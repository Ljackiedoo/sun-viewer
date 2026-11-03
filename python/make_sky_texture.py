"""
Turn NASA SVS "Deep Star Maps 2020" into the viewer's sky texture.

  python make_sky_texture.py cache/sky/starmap_2020_8k.exr ../assets/sky/starmap_8k.jpg [--stats]

Source: https://svs.gsfc.nasa.gov/4851 (starmap_2020_8k.exr, 8192 x 4096,
half-float linear RGB, celestial coordinates: centred on right ascension 0h,
right ascension increasing to the left, north up). Credit: NASA/Goddard Space
Flight Center Scientific Visualization Studio; Gaia data: ESA/Gaia/DPAC.

The sky is only a dim background, so HDR is not needed: values are scaled so
that the brightest stars just reach 1, encoded as sRGB (gamma spreads the 256
levels over the faint Milky Way, where they are needed) and saved as JPEG.
The viewer's sky shader decodes it back to linear light and dims it.

Reads OpenEXR with ZIP compression only (what the SVS files use), with numpy
and zlib, so no extra package is needed.
"""
import argparse
import struct
import zlib
from pathlib import Path

import numpy as np
from PIL import Image

# Value mapped to 1.0 (white), as a percentile of all pixel values: the
# brightest ~0.05 % (bright stars' cores) clip.
WHITE_PERCENTILE = 99.95


def read_exr_zip(path: Path) -> np.ndarray:
    """(H, W, 3) float32 RGB from a scanline OpenEXR file with ZIP compression and half channels."""
    with open(path, "rb") as f:
        assert f.read(4) == b"\x76\x2f\x31\x01", "not an OpenEXR file"
        f.read(4)                                            # version / flags
        channels, compression, window = [], None, None

        def cstr() -> str:
            b = b""
            while (c := f.read(1)) != b"\x00":
                b += c
            return b.decode()

        while name := cstr():
            cstr()                                           # attribute type
            data = f.read(struct.unpack("<I", f.read(4))[0])
            if name == "channels":
                i = 0
                while data[i] != 0:
                    j = data.index(b"\x00", i)
                    ch = data[i:j].decode()
                    ptype = struct.unpack("<i", data[j + 1:j + 5])[0]
                    channels.append((ch, ptype))
                    i = j + 1 + 16
            elif name == "compression":
                compression = data[0]
            elif name == "dataWindow":
                window = struct.unpack("<4i", data)
        assert compression == 3, "only ZIP compression (16 lines per block) is supported"
        assert all(t == 1 for _, t in channels), "only half-float channels are supported"
        w = window[2] - window[0] + 1
        h = window[3] - window[1] + 1
        lines_per_block = 16
        n_blocks = (h + lines_per_block - 1) // lines_per_block
        offsets = struct.unpack(f"<{n_blocks}Q", f.read(8 * n_blocks))
        names = [c for c, _ in channels]                     # stored alphabetically: B, G, R
        out = np.zeros((h, w, 3), np.float32)
        for off in offsets:
            f.seek(off)
            y0, size = struct.unpack("<ii", f.read(8))
            raw = np.frombuffer(zlib.decompress(f.read(size)), np.uint8)
            # Undo the ZIP predictor (each byte stored as its difference to the
            # previous one, + 128), then re-interleave the two halves of the buffer.
            t = (np.concatenate([[raw[0]], raw[0] + np.cumsum(raw[1:].astype(np.int64) - 128)]) & 0xFF).astype(np.uint8)
            half = (t.size + 1) // 2
            inter = np.empty(t.size, np.uint8)
            inter[0::2] = t[:half]
            inter[1::2] = t[half:]
            n_lines = min(lines_per_block, h - (y0 - window[1]))
            block = np.frombuffer(inter.tobytes(), "<f2").reshape(n_lines, len(names), w)
            row = y0 - window[1]
            for k, ch in enumerate(names):
                out[row:row + n_lines, :, "RGB".index(ch)] = block[:, k, :]
        return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("exr", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--stats", action="store_true", help="print the value range and stop")
    a = ap.parse_args()
    rgb = read_exr_zip(a.exr)
    lum = rgb.mean(axis=2)
    pct = np.percentile(lum[::4, ::4], [50, 90, 99, 99.9, WHITE_PERCENTILE, 100])
    print(f"{rgb.shape[1]} x {rgb.shape[0]}, mean luminance percentiles 50/90/99/99.9/{WHITE_PERCENTILE}/max:",
          " ".join(f"{p:.4g}" for p in pct))
    if a.stats:
        return
    white = float(np.percentile(rgb[::4, ::4].max(axis=2), WHITE_PERCENTILE))
    lin = np.clip(rgb / white, 0.0, 1.0)
    srgb = np.where(lin <= 0.0031308, 12.92 * lin, 1.055 * np.power(lin, 1 / 2.4) - 0.055)
    a.out.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray((srgb * 255.0 + 0.5).astype(np.uint8)).save(a.out, quality=92, subsampling=0)
    print(f"white = {white:.4g}; wrote {a.out} ({a.out.stat().st_size / 1e6:.1f} MB)")


if __name__ == "__main__":
    main()
