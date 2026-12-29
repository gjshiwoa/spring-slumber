# SPDX-License-Identifier: GPL-3.0-only
"""Bake a 64^3 OpenDRT LUT with NumPy. Run from the project root.

Adapted 2026-12-26 from OpenDRT v1.1.0 by Jed Smith (GPLv3).
https://github.com/jedypod/open-display-transform/blob/main/display-transforms/opendrt/OpenDRT.dctl
Standard look, SDR 100 nit, 10 nit grey, D65, sRGB surround.
Fixed linear Rec.709 input, encoded directly at gamma 1/2.2 so final skips pow.
The 13-stop log shaper and gamma 1/2.2 storage are specific to this pack.
"""

import numpy as np

# Combined linear Rec.709 to P3-D65 and inverse display transforms.
m = np.array([[0.8224619687143618, 0.17753803128563792, 2.3542835094129093e-17], [0.03319419885096162, 0.9668058011490387, 5.473306660908874e-17], [0.017082630721120033, 0.07239744066396345, 0.9105199286149169]])
back = np.array([[1.2249401762805605, -0.2249401762805599, 4.1515118508833165e-17], [-0.042056954709688205, 1.0420569547096878, -2.0119907101146523e-17], [-0.019637554590334436, -0.0786360455506318, 1.0982736001409659]])
tn_con = 1.66
tn_sh = 0.5
tn_toe = 0.003
tn_off = 0.005
rs_sa = 0.35
rs_rw = 0.25
rs_bw = 0.55
pt_lml = 0.25
pt_lml_r = 0.5
pt_lml_g = 0.0
pt_lml_b = 0.1
pt_lmh = 0.25
pt_lmh_r = 0.5
pt_lmh_b = 0.0
ptl_c = 0.06
ptl_m = 0.08
ptl_y = 0.06
ptm_low = 0.4
ptm_low_rng = 0.25
ptm_low_st = 0.5
ptm_high = -0.8
ptm_high_rng = 0.35
ptm_high_st = 0.4
brl = 0.0
brl_r = -2.5
brl_g = -1.5
brl_b = -1.5
brl_rng = 0.5
brl_st = 0.35
brlp = -0.5
brlp_r = -1.25
brlp_g = -1.25
brlp_b = -0.25
hc_r = 1.0
hc_r_rng = 0.3
hs_r = 0.6
hs_r_rng = 0.6
hs_g = 0.35
hs_g_rng = 1.0
hs_b = 0.66
hs_b_rng = 1.0
hs_c = 0.25
hs_c_rng = 1.0

def inverse_toe(x):
    return (x + np.sqrt(x * (x + 4 * tn_toe))) / 2
x = 0.18 + tn_off
v = inverse_toe(0.1)
peak = inverse_toe((1 + x * (v ** (-1 / tn_con) - 1) / 2 ** (6 * tn_sh + 4)) ** tn_con)
slope = x * ((v / peak) ** (-1 / tn_con) - 1)
q = x * (10 ** (1 / tn_con) - 1)

# Log-spaced input lattice, red varies fastest in the raw texture.
b, g, r = np.indices((64, 64, 64)) / 63
rgb = (2 ** (13 * np.stack([r, g, b], -1)) - 1) / 64 @ m.T
w = np.array([rs_rw, 1 - rs_rw - rs_bw, rs_bw])
rgb = rgb * (1 - rs_sa) + (rgb @ w)[..., None] * rs_sa + tn_off
t = np.linalg.norm(rgb, axis=-1) / np.sqrt(3)
rgb /= t[..., None]

def opp(rgb):
    r, g, b = np.moveaxis(rgb, -1, 0)
    return (r - b, g - (r + b) / 2)
a, b = opp(rgb)
d = np.hypot(a, b) / 2
d = 1.25 * d * d / (d + 0.25)
h = (np.arctan2(a, b) + np.pi + 1.10714931) % (2 * np.pi)

def ga(o, width=0.66):
    return np.exp(-(np.fmod(h - o + np.pi, 2 * np.pi) - np.pi) ** 2 / width)

# Hue windows and brilliance adjustment.
R, G, B = (ga(0.1), ga(4.3), ga(2.3))
U, V = (ga(-0.4), ga(2.5))
t *= 2 ** ((brl + brl_r * R + brl_g * G + brl_b * B) * d ** (1 / brl_st) * (t / (t + 1)) ** (1 - brl_rng))
f = (t / (t + q)) ** (tn_con / 1.1)
y = (t / (t + slope)) ** (tn_con / 1.1)
rgb[..., 1:] *= (1 + hc_r * ((1 - f) * (1 - d) + d * f) * d * R * (1 - 2 * (1 - f) ** (1 / hc_r_rng)))[..., None]

def rot(r, g, b):
    return np.stack([b - g, r - b, g - r], -1) * d[..., None]
rgb += rot(U * hs_r * f ** (1 / hs_r_rng), -G * hs_g * f ** (1 / hs_g_rng), -V * hs_b * f ** (1 / hs_b_rng))
rgb += rot(-ga(3.3, 0.5) * hs_c * (1 - f) ** (1 / hs_c_rng), 0 * f, 0 * f)

# Purity compression and midrange compensation.
low = 1 + 4 * (1 - f) * (pt_lml + pt_lml_r * U + pt_lml_g * G + pt_lml_b * V)
high = (1 - d * (pt_lmh_r * U + pt_lmh_b * V)) * (1 - pt_lmh * d)
purity = (1 - f ** low) ** high
purity *= 1 + ptm_low * np.exp(-2 * d * d / ptm_low_st) * (1 - f) ** (1 / ptm_low_rng)
purity *= 1 + ptm_high * np.exp(-2 * d * d / ptm_high_st) * f ** (1 / (4 * ptm_high_rng))
rgb = 1 + (rgb - 1) * purity[..., None]
rgb = (rgb - (rgb @ w)[..., None] * rs_sa) / (1 - rs_sa) @ back.T

# Display brilliance and soft gamut bounds.
z = np.hypot(*opp(rgb)) / 4
rgb *= np.exp2((brlp + d * (brlp_r * R + brlp_g * G + brlp_b * B)) * 1.1 * z * z / (z + 0.1) * y)[..., None]
k = np.array([ptl_c, ptl_m, ptl_y])
rgb = np.where(rgb > 10 * k, rgb, k * np.logaddexp(0, rgb / k))
y *= peak
rgb *= (y * y / (y + tn_toe))[..., None]

# Check neutral ramp before quantizing the gamma 1/2.2 encoding.
assert np.isfinite(rgb).all()
neutral = rgb[np.arange(64), np.arange(64), np.arange(64)]
assert np.max(np.ptp(neutral, axis=1)) < 1e-5
assert np.all(np.diff(neutral[:, 0]) > 0)
np.rint((rgb.clip(0, 1) ** (1.0 / 2.2)) * 255).astype('uint8').tofile('shaders/textures/opendrt.dat')
