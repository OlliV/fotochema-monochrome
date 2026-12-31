#!/usr/bin/env python3
"""Fotochema Wide Gamut (FWG) reference math, version 1.0. Needs only numpy.

Run it to check every property in the spec and rewrite fwg_reference.json.
This is the arbiter for constants and test vectors, not production code.
"""
import json, os
import numpy as np

# ---- Normative inputs. Everything else is derived from these. ----
PRIM_D65 = ((0.8000, 0.2920), (0.0200, 1.0500), (0.0710, -0.0750))
XY_D65 = (0.3127, 0.3290)
XYZ_D50 = np.array([0.9642, 1.0, 0.8249])          # ICC PCS illuminant
BRADFORD = np.array([[0.8951, 0.2664, -0.1614],
                     [-0.7502, 1.7135, 0.0367],
                     [0.0389, -0.0685, 1.0296]])
GREY, STEPS, KNEE = 0.18, 16.0, 0.18 / 32.0        # 1/16 per stop, knee 5 stops under grey

def xy_to_XYZ(xy):
    x, y = xy
    return np.array([x / y, 1.0, (1 - x - y) / y])

XYZ_D65 = xy_to_XYZ(XY_D65)

def cat(src, dst):
    """Linear Bradford adaptation, XYZ(src white) -> XYZ(dst white)."""
    return np.linalg.inv(BRADFORD) @ np.diag((BRADFORD @ dst) / (BRADFORD @ src)) @ BRADFORD

def npm(prim, white):
    P = np.array([[x, y, 1 - x - y] for x, y in prim]).T
    return P * np.linalg.solve(P, white)

M65 = npm(PRIM_D65, XYZ_D65)                       # FWG linear -> XYZ relative to D65
M50 = cat(XYZ_D65, XYZ_D50) @ M65                  # FWG linear -> XYZ relative to D50

# name: (primaries, native white XYZ)
SPACES = {
    "sRGB / Rec.709": (((.64, .33), (.30, .60), (.15, .06)), XYZ_D65),
    "Display P3": (((.68, .32), (.265, .69), (.15, .06)), XYZ_D65),
    "Adobe RGB": (((.64, .33), (.21, .71), (.15, .06)), XYZ_D65),
    "Rec.2020": (((.708, .292), (.170, .797), (.131, .046)), XYZ_D65),
    "ProPhoto RGB": (((.7347, .2653), (.1596, .8404), (.0366, .0001)), XYZ_D50),
    "ACEScg": (((.713, .293), (.165, .830), (.128, .044)), xy_to_XYZ((.32168, .33767))),
    "DaVinci WG": (((.8, .313), (.1682, .9877), (.079, -.1155)), XYZ_D65),
}
def to_fwg(name):
    p, w = SPACES[name]
    return np.linalg.inv(M65) @ cat(w, XYZ_D65) @ npm(p, w)

# ---- FWG Log ----
def encode(L, dtype=np.float32):
    L = np.asarray(L, dtype); f = dtype
    a = np.abs(L) * f(1 / KNEE)
    with np.errstate(over="ignore", invalid="ignore"):
        a2 = a * a
        small = a * (f(1) + a2 * (f(-1/6) + a2 * (f(3/40) - a2 * f(15/336))))
        mid = np.log(a + np.sqrt(a2 + f(1)))
        big = np.log(np.maximum(a, f(1))) + f(np.log(2))
    h = np.where(a < f(.125), small, np.where(a < f(4096), mid, big))
    return np.copysign(h * f(1 / (STEPS * np.log(2))), L)

def decode(V, dtype=np.float32):
    V = np.asarray(V, dtype); f = dtype
    u = np.abs(V) * f(STEPS * np.log(2)); u2 = u * u
    small = u * (f(1) + u2 * (f(1/6) + u2 * (f(1/120) + u2 * f(1/5040))))
    e = np.exp(u)
    return np.copysign(np.where(u < f(.5), small, f(.5) * (e - f(1) / e)) * f(KNEE), V)

to_container = lambda V: 0.9375 * V + 0.0625       # V in [-1/15, 1] -> [0, 1]
from_container = lambda U: (U - 0.0625) / 0.9375

# ---- Gamut compression (ACES RGC curve, applied in the destination's linear RGB) ----
def compress(rgb, limit, thr=0.8, p=1.2):
    rgb = np.asarray(rgb, float); limit = np.asarray(limit, float)
    A = rgb.max(-1, keepdims=True); aA = np.abs(A)
    d = np.divide(A - rgb, aA, out=np.zeros_like(rgb), where=aA > 0)
    s = (limit - thr) / (((1 - thr) / (limit - thr)) ** -p - 1) ** (1 / p)
    t = np.maximum(d - thr, 0) / s
    return A - np.where(d < thr, d, thr + s * t / (1 + t ** p) ** (1 / p)) * aA

# Default limits: largest distance reached by Pointer's surface colours, P3 and Rec.2020, rounded up
LIMITS = {"sRGB / Rec.709": (1.60, 1.10, 1.12), "Display P3": (1.33, 1.07, 1.02),
          "Adobe RGB": (1.14, 1.13, 1.08), "Rec.2020": (1.04, 1.01, 1.01)}

def fit_at_luminance(rgb, Y):
    """Towards the grey of luminance Y (0..1) until the destination holds it. For where luminance has to stay."""
    d = np.asarray(rgb, float) - Y
    with np.errstate(divide="ignore", invalid="ignore"):
        k = np.where(d > 0, (1 - Y) / d, np.where(d < 0, -Y / d, 1.0))
    return Y + min(1.0, k.min()) * d

def s15(m): return np.round(np.asarray(m) * 65536).astype(int)

def icc_columns():
    """s15Fixed16 columns nudged so each row sums to the D50 white exactly."""
    c = s15(M50); w = s15(XYZ_D50)
    for i in range(3):
        j = int(np.argmax(np.abs(M50[i]))); c[i, j] += w[i] - c[i].sum()
    return c, w

def main():
    inv = np.linalg.inv
    chk = {}
    # 1. white, and D50/D65 path agreement
    chk["white_error"] = float(max(abs(M65.sum(1) - XYZ_D65).max(), abs(M50.sum(1) - XYZ_D50).max()))
    p, w = SPACES["ProPhoto RGB"]
    chk["d50_vs_d65_path_difference"] = float(abs(inv(M50) @ npm(p, w) - to_fwg("ProPhoto RGB")).max())
    # 2. containment: every matrix into FWG is non-negative
    chk["min_matrix_entry"] = {n: float(to_fwg(n).min()) for n in SPACES}
    # 3. log round trip in float32, relative, both signs
    L = np.concatenate([np.logspace(-30, 30, 200001), [.18, 1.0, 184.32]]).astype(np.float32)
    for s in (1, -1):
        r = decode(encode(s * L)); chk[f"log_roundtrip_rel_{'pos' if s>0 else 'neg'}_1e-6..1e4"] = float((abs(r / (s * L) - 1)[(L > 1e-6) & (L < 1e4)]).max())
    chk["log_monotonic_f32"] = bool((np.diff(encode(np.sort(L))) >= 0).all())
    x = np.logspace(-9, 6, 100001)
    exact = np.arcsinh(x / KNEE) / (STEPS * np.log(2))
    chk["log_forward_max_abs_error_f32"] = float(abs(encode(x.astype(np.float32)).astype(float) - exact).max())
    # 4. matrix round trip in float32
    rng = np.random.default_rng(1); X = (10 ** rng.uniform(-4, 2, (200000, 1)) * rng.uniform(0, 1, (200000, 3))).astype(np.float32)
    for n in ("sRGB / Rec.709", "ProPhoto RGB"):
        A = to_fwg(n); B = inv(A).astype(np.float32); A = A.astype(np.float32)
        chk[f"matrix_roundtrip_f32 {n}"] = float((abs((X @ A.T) @ B.T - X).max(1) / X.max(1)).max())
    # 5. wrong use: D65 matrix read as if it were D50, without adaptation
    fL = lambda t: np.where(t > 216/24389, np.cbrt(t), (24389/27*t+16)/116)
    F = fL(XYZ_D65 / XYZ_D50); lab = (116*F[1]-16, 500*(F[0]-F[1]), 200*(F[1]-F[2]))
    chk["untagged_white_deltaE76"] = float(np.hypot(lab[1], lab[2]))
    # 6. compression maps the limit onto the boundary
    lim = np.array([1.6, 1.6, 1.6]); chk["compress_limit_min"] = float(compress([1., -.6, 1.], lim).min())

    for n, l in LIMITS.items():                    # full P3 and Rec.2020 cubes must land in gamut, greys untouched
        g = np.stack(np.meshgrid(*[np.linspace(0, 1, 17)] * 3), -1).reshape(-1, 3)[1:]
        t = np.linspace(0, 1, 1025)[1:]            # and the edges of the cubes, where the furthest colours are
        g = np.concatenate([g] + [np.insert(np.tile(np.array(e, float), (len(t), 1)), i, t, axis=1) for i in range(3) for e in ((0, 0), (0, 1), (1, 0), (1, 1))])
        q = np.concatenate([g @ (inv(to_fwg(n)) @ to_fwg(k)).T for k in ("Display P3", "Rec.2020")])
        chk[f"compressed_min {n}"] = float(compress(q, l).min())
        chk[f"compressed_max {n}"] = float(compress(q, l).max())   # above 1: still needs the clip, or scaling
        r = np.linspace(0, l[0], 2001); y = 1 - compress(np.stack([1 - r, 1 + 0 * r, 1 + 0 * r], -1), l)[:, 0]
        chk[f"compress_monotonic {n}"] = bool((np.diff(y) > 0).all())
    c_, w_ = icc_columns(); chk["icc_rows_sum_to_white"] = bool((c_.sum(1) == w_).all()); chk["icc_max_nudge_lsb"] = int(abs(c_ - s15(M50)).max())

    # vectors
    lin = [-.0045, -.001, 0, 1e-6, .0001, .001, .005625, .01, .045, .09, .18, .36, .9, 1, 4, 16, 184.32, 1000]
    lv = [(float(v), float(np.arcsinh(v / KNEE) / (STEPS * np.log(2)))) for v in lin]
    cc = {}
    for n in ("sRGB / Rec.709", "Display P3", "Adobe RGB", "Rec.2020", "ProPhoto RGB"):
        cc[n] = {k: to_fwg(n).dot(v).tolist() for k, v in dict(red=[1,0,0], green=[0,1,0], blue=[0,0,1], white=[1,1,1], mix=[.5,.2,.1]).items()}
    cols, wt = icc_columns()
    prim50 = (M50 / M50.sum(0))[:2].T
    out = dict(name="Fotochema Wide Gamut", version="1.0", primaries_xy_D65=PRIM_D65, primaries_xy_D50_adapted=prim50.tolist(),
        XYZ_D65=XYZ_D65.tolist(), XYZ_D50=XYZ_D50.tolist(), CAT_D65_to_D50=cat(XYZ_D65, XYZ_D50).tolist(), CAT_D50_to_D65=cat(XYZ_D50, XYZ_D65).tolist(),
        FWG_to_XYZ_D65=M65.tolist(), XYZ_D65_to_FWG=inv(M65).tolist(), FWG_to_XYZ_D50=M50.tolist(), XYZ_D50_to_FWG=inv(M50).tolist(),
        to_FWG={n: to_fwg(n).tolist() for n in SPACES}, from_FWG={n: inv(to_fwg(n)).tolist() for n in SPACES},
        icc_s15Fixed16_columns_rXYZ_gXYZ_bXYZ=[["%08X" % (int(v) & 0xFFFFFFFF) for v in cols[:, j]] for j in range(3)],
        icc_white=["%08X" % int(v) for v in wt], icc_chad=[["%08X" % (int(v) & 0xFFFFFFFF) for v in r] for r in s15(cat(XYZ_D65, XYZ_D50))],
        gamut_compression=dict(threshold=.8, power=1.2, limits=LIMITS, vectors_FWG_to_destination=[
            dict(destination=n, FWG=v, linear=(inv(to_fwg(n)) @ v).tolist(), compressed=compress(inv(to_fwg(n)) @ v, LIMITS[n]).tolist())
            for n in LIMITS for v in ([.18, .18, .18], [.7, .1, .1], [.1, .6, .15], [.1, .15, .8])]),
        log=dict(knee=KNEE, steps_per_unit_stop=STEPS, vectors_linear_to_V=lv, vectors_V_to_container=[(v, to_container(v)) for _, v in lv]), colour_vectors_linear_to_FWG=cc, checks=chk)
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "fwg_reference.json"), "w") as f:
        json.dump(out, f, indent=1)
    return out

if __name__ == "__main__":
    np.set_printoptions(precision=10, suppress=True, linewidth=140)
    o = main()
    for k, v in o.items(): print(k, np.array(v) if isinstance(v, list) and k not in("icc_chad","icc_white") and not k.startswith("icc") else (json.dumps(v, indent=0) if isinstance(v, dict) else v))
