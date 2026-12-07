"""Hidden ownership mark for web copies of photographs.

A keyed pattern of very small brightness changes (about one and a half levels out of 255) is spread
over the whole picture. The eye cannot see it. With the key, `check` measures how strongly a file
carries the pattern, including after it has been re-saved or resized back to its published size.
It is evidence of where a file came from, not a lock: heavy cropping or editing can remove it.

  python3 tools/wlmark.py check <image> [more images]     (needs WL_MARK_KEY in the environment)
"""
import os, sys
import numpy as np
from PIL import Image

CELL, AMP = 24, 1.5

def _rand(key, n):
    h = 2166136261
    for b in key.encode('utf-8'): h = ((h ^ b) * 16777619) & 0xFFFFFFFF
    out = np.empty(n, dtype=np.float32); a = h
    for i in range(n):                      # mulberry32, mirrored in the portal's JavaScript
        a = (a + 0x6D2B79F5) & 0xFFFFFFFF
        t = ((a ^ (a >> 15)) * (a | 1)) & 0xFFFFFFFF
        t ^= (t + (((t ^ (t >> 7)) * (t | 61)) & 0xFFFFFFFF)) & 0xFFFFFFFF
        out[i] = 1.0 if ((t ^ (t >> 14)) & 0xFFFFFFFF) & 1 else -1.0
    return out

def _grid(w, h): return -(-w // CELL), -(-h // CELL)

def pattern(key, w, h):
    gw, gh = _grid(w, h)
    g = _rand(key, gw * gh).reshape(gh, gw)
    img = Image.fromarray(((g + 1) * 127.5).astype(np.uint8), 'L').resize((gw * CELL, gh * CELL), Image.BILINEAR).crop((0, 0, w, h))
    return (np.asarray(img, dtype=np.float32) / 127.5 - 1.0) * AMP

def _busy(lum, w, h):
    """How textured each part of the picture is, as a smooth map. Busy areas hide a stronger mark."""
    gw, gh = _grid(w, h)
    pad = np.pad(lum, ((0, gh * CELL - h), (0, gw * CELL - w)), mode='edge').reshape(gh, CELL, gw, CELL)
    sd = pad.std(axis=(1, 3))
    m = Image.fromarray(np.clip(sd * 8, 0, 255).astype(np.uint8), 'L').resize((gw * CELL, gh * CELL), Image.BILINEAR).crop((0, 0, w, h))
    return np.asarray(m, dtype=np.float32) / 8

def embed(im, key):
    a = np.asarray(im.convert('RGB'), dtype=np.float32)
    gain = 1 + np.clip(_busy(a.mean(axis=2), im.width, im.height) / 5, 0, 3)
    p = (pattern(key, im.width, im.height) * gain)[:, :, None]
    p = np.where(a.mean(axis=2, keepdims=True) > 250, -np.abs(p), p)   # never push pure white past white
    return Image.fromarray(np.clip(a + p, 0, 255).round().astype(np.uint8), 'RGB')

def _resid(g, norm=False):
    pad = np.pad(g, 1, mode='edge')
    nb = sum(pad[1 + dy:1 + dy + g.shape[0], 1 + dx:1 + dx + g.shape[1]] for dy in (-1, 0, 1) for dx in (-1, 0, 1) if (dy, dx) != (0, 0)) / 8
    r = g - nb
    if not norm: return r
    p2 = np.pad(np.abs(r), 1, mode='edge')
    local = sum(p2[1 + dy:1 + dy + g.shape[0], 1 + dx:1 + dx + g.shape[1]] for dy in (-1, 0, 1) for dx in (-1, 0, 1)) / 9
    return r / (1 + local)

def score(im, key, size=None):
    """How many standard deviations the key's pattern stands out against 300 wrong keys. Above about 6 is a match."""
    if size and im.size != tuple(size): im = im.resize(size, Image.LANCZOS)
    w, h = im.size; gw, gh = _grid(w, h)
    lum = np.asarray(im.convert('L'), dtype=np.float32)
    lum = np.pad(lum, ((0, gh * CELL - h), (0, gw * CELL - w)), mode='edge')
    r = _resid(lum.reshape(gh, CELL, gw, CELL).mean(axis=(1, 3)), True).ravel()
    def corr(k): return float((_resid(_rand(k, gw * gh).reshape(gh, gw)).ravel() * r).sum())
    null = np.array([corr('%s#null#%d' % (key, i)) for i in range(300)])
    return (corr(key) - null.mean()) / (null.std() + 1e-9)

if __name__ == '__main__':
    key = os.environ.get('WL_MARK_KEY')
    if len(sys.argv) < 3 or sys.argv[1] != 'check' or not key: sys.exit(__doc__)
    for f in sys.argv[2:]:
        z = score(Image.open(f), key)
        print('%-28s score %6.1f  %s' % (os.path.basename(f), z, 'carries the mark' if z > 6 else 'no mark found'))
