# SPDX-License-Identifier: GPL-3.0-only
"""Bake a Z-stacked 32^3 x 8 OpenDRT v1.1.0 3D LUT with NumPy. Run from the project root.

Adapted from OpenDRT v1.1.0 by Jed Smith (GPLv3).
https://github.com/jedypod/open-display-transform/blob/main/display-transforms/opendrt/OpenDRT.dctl
All 8 official Look Presets (0=Standard, 1=Arriba, 2=Sylvan, 3=Colorful, 4=Aery,
5=Dystopic, 6=Umbra, 7=Base), SDR 100 nit, 10 nit grey, sRGB Display
(2.2 power / Rec.709, bright surround tn_su=2), linear Rec.709 input.
Encoded directly at gamma 1/2.2 so final skips pow.
The 13-stop log shaper, gamma 1/2.2 storage, and 32x32x256 Z-stacked atlas are
specific to this pack (768 KB raw, fits OpenGL 3.3 GL_MAX_3D_TEXTURE_SIZE=256).
"""

import numpy as np

LUT_SIZE = 32

# Color space and CAT02 chromatic adaptation matrices from OpenDRT v1.1.0.
M_REC709_TO_XYZ = np.array([
    [0.412390799265959229, 0.357584339383878125, 0.180480788401834347],
    [0.212639005871510217, 0.71516867876775625,  0.0721923153607337414],
    [0.0193308187155918181, 0.119194779794626018, 0.950532152249661033],
])
M_XYZ_TO_P3D65 = np.array([
    [ 2.49349691194142542, -0.93138361791912383, -0.402710784450716841],
    [-0.829488969561574696, 1.76266406031834655,  0.0236246858419435941],
    [ 0.0358458302437844531, -0.0761723892680418041, 0.956884524007687309],
])
M_P3D65_TO_XYZ = np.array([
    [ 0.486570948648216151, 0.265667693169093,    0.198217285234362467],
    [ 0.228974564069748754, 0.691738521836506193, 0.079286914093744984],
    [-4.00000000000000029e-17, 0.0451133818589026167, 1.04394436890097575],
])
M_XYZ_TO_REC709 = np.array([
    [ 3.24096994190452348, -1.53738317757009435, -0.498610760293003552],
    [-0.969243636280879506, 1.87596750150771996,  0.0415550574071755843],
    [ 0.0556300796969936354, -0.20397695888897649, 1.05697151424287816],
])
M_REC709_TO_P3D65 = M_XYZ_TO_P3D65 @ M_REC709_TO_XYZ

# Creative whitepoint CAT02 matrices (D65 source) and Rec.709 peak normalizers.
# cwp index: 0=D93, 1=D75, 2=D65, 3=D60, 4=D55, 5=D50.
CWP_CAT = {
    0: np.array([
        [ 0.95703423023223877, -0.0247171502560377121, 0.0624028593301773071],
        [-0.0179296955466270447, 0.990019857883453369, 0.0248119533061981201],
        [ 0.00127589143812656403, 0.00427919067442417058, 1.29345715045928955],
    ]),
    1: np.array([
        [ 0.981001079082489014, -0.0116619253531098366, 0.0265614092350006104],
        [-0.00843488052487373352, 0.996506094932556152, 0.0105696544051170349],
        [ 0.000552809564396739006, 0.00179840810596942902, 1.12374722957611084],
    ]),
    2: np.eye(3),
    3: np.array([
        [ 1.01182246208190918,  0.00778879318386316299, -0.0157783031463623047],
        [ 0.00561682833358645439, 1.00150644779205322,  -0.00628517568111419678],
        [-0.000335735734552145004, -0.0010509500280022619, 0.927366673946380615],
    ]),
    4: np.array([
        [ 1.02585089206695557,  0.0179439820349216461, -0.0332137793302536011],
        [ 0.0129133854061365128, 1.00214779376983643,  -0.0132421031594276428],
        [-0.000719940289855003032, -0.00218106806278228803, 0.84868013858795166],
    ]),
    5: np.array([
        [ 1.04257404804229736,  0.03089117631316185,   -0.052812620997428894],
        [ 0.0221935361623764038, 1.00185668468475342,  -0.0210737623274326324],
        [-0.00116488314233720303, -0.00342052709311246915, 0.761789083480834961],
    ]),
}
CWP_NORM_REC709 = {
    0: 0.744192699063,
    1: 0.873470832146,
    2: 1.0,
    3: 0.955936992163,
    4: 0.905671332781,
    5: 0.850004385027,
}

# Official OpenDRT v1.1.0 Look Presets (order matches OpenDRT.dctl look_preset 0..7).
LOOK_PRESETS = [
    ("Standard", dict(
        tn_con=1.66, tn_sh=0.5, tn_toe=0.003, tn_off=0.005,
        tn_hcon_enable=0, tn_hcon=0.0, tn_hcon_pv=1.0, tn_hcon_st=4.0,
        tn_lcon_enable=0, tn_lcon=0.0, tn_lcon_w=0.5,
        cwp=2, cwp_lm=0.25,
        rs_sa=0.35, rs_rw=0.25, rs_bw=0.55,
        pt_lml=0.25, pt_lml_r=0.5, pt_lml_g=0.0, pt_lml_b=0.1,
        pt_lmh=0.25, pt_lmh_r=0.5, pt_lmh_b=0.0,
        ptl_enable=1, ptl_c=0.06, ptl_m=0.08, ptl_y=0.06,
        ptm_enable=1, ptm_low=0.4, ptm_low_rng=0.25, ptm_low_st=0.5,
        ptm_high=-0.8, ptm_high_rng=0.35, ptm_high_st=0.4,
        brl_enable=1, brl=0.0, brl_r=-2.5, brl_g=-1.5, brl_b=-1.5, brl_rng=0.5, brl_st=0.35,
        brlp_enable=1, brlp=-0.5, brlp_r=-1.25, brlp_g=-1.25, brlp_b=-0.25,
        hc_enable=1, hc_r=1.0, hc_r_rng=0.3,
        hs_rgb_enable=1, hs_r=0.6, hs_r_rng=0.6, hs_g=0.35, hs_g_rng=1.0, hs_b=0.66, hs_b_rng=1.0,
        hs_cmy_enable=1, hs_c=0.25, hs_c_rng=1.0, hs_m=0.0, hs_m_rng=1.0, hs_y=0.0, hs_y_rng=1.0,
    )),
    ("Arriba", dict(
        tn_con=1.05, tn_sh=0.5, tn_toe=0.1, tn_off=0.01,
        tn_hcon_enable=0, tn_hcon=0.0, tn_hcon_pv=1.0, tn_hcon_st=4.0,
        tn_lcon_enable=1, tn_lcon=1.5, tn_lcon_w=0.2,
        cwp=2, cwp_lm=0.25,
        rs_sa=0.35, rs_rw=0.25, rs_bw=0.55,
        pt_lml=0.25, pt_lml_r=0.45, pt_lml_g=0.0, pt_lml_b=0.1,
        pt_lmh=0.25, pt_lmh_r=0.25, pt_lmh_b=0.0,
        ptl_enable=1, ptl_c=0.06, ptl_m=0.08, ptl_y=0.06,
        ptm_enable=1, ptm_low=1.0, ptm_low_rng=0.4, ptm_low_st=0.5,
        ptm_high=-0.8, ptm_high_rng=0.66, ptm_high_st=0.6,
        brl_enable=1, brl=0.0, brl_r=-2.5, brl_g=-1.5, brl_b=-1.5, brl_rng=0.5, brl_st=0.35,
        brlp_enable=1, brlp=0.0, brlp_r=-1.7, brlp_g=-2.0, brlp_b=-0.5,
        hc_enable=1, hc_r=1.0, hc_r_rng=0.3,
        hs_rgb_enable=1, hs_r=0.6, hs_r_rng=0.8, hs_g=0.35, hs_g_rng=1.0, hs_b=0.66, hs_b_rng=1.0,
        hs_cmy_enable=1, hs_c=0.15, hs_c_rng=1.0, hs_m=0.0, hs_m_rng=1.0, hs_y=0.0, hs_y_rng=1.0,
    )),
    ("Sylvan", dict(
        tn_con=1.6, tn_sh=0.5, tn_toe=0.01, tn_off=0.01,
        tn_hcon_enable=0, tn_hcon=0.0, tn_hcon_pv=1.0, tn_hcon_st=4.0,
        tn_lcon_enable=1, tn_lcon=0.25, tn_lcon_w=0.75,
        cwp=2, cwp_lm=0.25,
        rs_sa=0.25, rs_rw=0.25, rs_bw=0.55,
        pt_lml=0.15, pt_lml_r=0.5, pt_lml_g=0.15, pt_lml_b=0.1,
        pt_lmh=0.25, pt_lmh_r=0.15, pt_lmh_b=0.15,
        ptl_enable=1, ptl_c=0.05, ptl_m=0.08, ptl_y=0.05,
        ptm_enable=1, ptm_low=0.5, ptm_low_rng=0.5, ptm_low_st=0.5,
        ptm_high=-0.8, ptm_high_rng=0.5, ptm_high_st=0.5,
        brl_enable=1, brl=-1.0, brl_r=-2.0, brl_g=-2.0, brl_b=0.0, brl_rng=0.25, brl_st=0.25,
        brlp_enable=1, brlp=-1.0, brlp_r=-0.5, brlp_g=-0.25, brlp_b=-0.25,
        hc_enable=1, hc_r=1.0, hc_r_rng=0.4,
        hs_rgb_enable=1, hs_r=0.6, hs_r_rng=1.15, hs_g=0.8, hs_g_rng=1.25, hs_b=0.6, hs_b_rng=1.0,
        hs_cmy_enable=1, hs_c=0.25, hs_c_rng=0.25, hs_m=0.25, hs_m_rng=0.5, hs_y=0.35, hs_y_rng=0.5,
    )),
    ("Colorful", dict(
        tn_con=1.5, tn_sh=0.5, tn_toe=0.003, tn_off=0.003,
        tn_hcon_enable=0, tn_hcon=0.0, tn_hcon_pv=1.0, tn_hcon_st=4.0,
        tn_lcon_enable=1, tn_lcon=0.4, tn_lcon_w=0.5,
        cwp=2, cwp_lm=0.25,
        rs_sa=0.35, rs_rw=0.25, rs_bw=0.55,
        pt_lml=0.5, pt_lml_r=1.0, pt_lml_g=0.0, pt_lml_b=0.5,
        pt_lmh=0.15, pt_lmh_r=0.15, pt_lmh_b=0.15,
        ptl_enable=1, ptl_c=0.05, ptl_m=0.06, ptl_y=0.05,
        ptm_enable=1, ptm_low=0.8, ptm_low_rng=0.5, ptm_low_st=0.4,
        ptm_high=-0.8, ptm_high_rng=0.4, ptm_high_st=0.4,
        brl_enable=1, brl=0.0, brl_r=-1.25, brl_g=-1.25, brl_b=-0.25, brl_rng=0.3, brl_st=0.5,
        brlp_enable=1, brlp=-0.5, brlp_r=-1.25, brlp_g=-1.25, brlp_b=-0.5,
        hc_enable=1, hc_r=1.0, hc_r_rng=0.4,
        hs_rgb_enable=1, hs_r=0.5, hs_r_rng=0.8, hs_g=0.35, hs_g_rng=1.0, hs_b=0.5, hs_b_rng=1.0,
        hs_cmy_enable=1, hs_c=0.25, hs_c_rng=1.0, hs_m=0.0, hs_m_rng=1.0, hs_y=0.25, hs_y_rng=1.0,
    )),
    ("Aery", dict(
        tn_con=1.15, tn_sh=0.5, tn_toe=0.04, tn_off=0.006,
        tn_hcon_enable=0, tn_hcon=0.0, tn_hcon_pv=0.0, tn_hcon_st=0.5,
        tn_lcon_enable=1, tn_lcon=0.5, tn_lcon_w=2.0,
        cwp=1, cwp_lm=0.25,
        rs_sa=0.25, rs_rw=0.2, rs_bw=0.5,
        pt_lml=0.0, pt_lml_r=0.5, pt_lml_g=0.15, pt_lml_b=0.1,
        pt_lmh=0.0, pt_lmh_r=0.1, pt_lmh_b=0.0,
        ptl_enable=1, ptl_c=0.05, ptl_m=0.08, ptl_y=0.05,
        ptm_enable=1, ptm_low=0.8, ptm_low_rng=0.35, ptm_low_st=0.5,
        ptm_high=-0.9, ptm_high_rng=0.5, ptm_high_st=0.3,
        brl_enable=1, brl=-3.0, brl_r=0.0, brl_g=0.0, brl_b=1.0, brl_rng=0.8, brl_st=0.15,
        brlp_enable=1, brlp=-1.0, brlp_r=-1.0, brlp_g=-1.0, brlp_b=0.0,
        hc_enable=1, hc_r=0.5, hc_r_rng=0.25,
        hs_rgb_enable=1, hs_r=0.6, hs_r_rng=1.0, hs_g=0.35, hs_g_rng=2.0, hs_b=0.5, hs_b_rng=1.5,
        hs_cmy_enable=1, hs_c=0.35, hs_c_rng=1.0, hs_m=0.25, hs_m_rng=1.0, hs_y=0.35, hs_y_rng=0.5,
    )),
    ("Dystopic", dict(
        tn_con=1.6, tn_sh=0.5, tn_toe=0.01, tn_off=0.008,
        tn_hcon_enable=1, tn_hcon=0.25, tn_hcon_pv=0.0, tn_hcon_st=1.0,
        tn_lcon_enable=1, tn_lcon=1.0, tn_lcon_w=0.75,
        cwp=3, cwp_lm=0.25,
        rs_sa=0.2, rs_rw=0.25, rs_bw=0.55,
        pt_lml=0.15, pt_lml_r=0.0, pt_lml_g=0.0, pt_lml_b=0.0,
        pt_lmh=0.0, pt_lmh_r=0.0, pt_lmh_b=0.0,
        ptl_enable=1, ptl_c=0.05, ptl_m=0.08, ptl_y=0.05,
        ptm_enable=1, ptm_low=0.25, ptm_low_rng=0.25, ptm_low_st=0.8,
        ptm_high=-0.8, ptm_high_rng=0.6, ptm_high_st=0.25,
        brl_enable=1, brl=-2.0, brl_r=-2.0, brl_g=-2.0, brl_b=0.0, brl_rng=0.35, brl_st=0.35,
        brlp_enable=1, brlp=0.0, brlp_r=-1.0, brlp_g=-1.0, brlp_b=-1.0,
        hc_enable=1, hc_r=1.0, hc_r_rng=0.25,
        hs_rgb_enable=1, hs_r=0.7, hs_r_rng=1.33, hs_g=1.0, hs_g_rng=2.0, hs_b=0.75, hs_b_rng=2.0,
        hs_cmy_enable=1, hs_c=1.0, hs_c_rng=0.5, hs_m=1.0, hs_m_rng=1.0, hs_y=1.0, hs_y_rng=0.765,
    )),
    ("Umbra", dict(
        tn_con=1.8, tn_sh=0.5, tn_toe=0.001, tn_off=0.015,
        tn_hcon_enable=0, tn_hcon=0.0, tn_hcon_pv=1.0, tn_hcon_st=4.0,
        tn_lcon_enable=1, tn_lcon=1.0, tn_lcon_w=1.0,
        cwp=5, cwp_lm=0.25,
        rs_sa=0.35, rs_rw=0.25, rs_bw=0.55,
        pt_lml=0.0, pt_lml_r=0.5, pt_lml_g=0.0, pt_lml_b=0.15,
        pt_lmh=0.25, pt_lmh_r=0.25, pt_lmh_b=0.0,
        ptl_enable=1, ptl_c=0.05, ptl_m=0.06, ptl_y=0.05,
        ptm_enable=1, ptm_low=0.4, ptm_low_rng=0.35, ptm_low_st=0.66,
        ptm_high=-0.6, ptm_high_rng=0.45, ptm_high_st=0.45,
        brl_enable=1, brl=-2.0, brl_r=-4.5, brl_g=-3.0, brl_b=-4.0, brl_rng=0.35, brl_st=0.3,
        brlp_enable=1, brlp=0.0, brlp_r=-2.0, brlp_g=-1.0, brlp_b=-0.5,
        hc_enable=1, hc_r=1.0, hc_r_rng=0.35,
        hs_rgb_enable=1, hs_r=0.66, hs_r_rng=1.0, hs_g=0.5, hs_g_rng=2.0, hs_b=0.85, hs_b_rng=2.0,
        hs_cmy_enable=1, hs_c=0.0, hs_c_rng=1.0, hs_m=0.25, hs_m_rng=1.0, hs_y=0.66, hs_y_rng=0.66,
    )),
    ("Base", dict(
        tn_con=1.66, tn_sh=0.5, tn_toe=0.003, tn_off=0.005,
        tn_hcon_enable=0, tn_hcon=0.0, tn_hcon_pv=1.0, tn_hcon_st=4.0,
        tn_lcon_enable=0, tn_lcon=0.0, tn_lcon_w=0.5,
        cwp=2, cwp_lm=0.25,
        rs_sa=0.35, rs_rw=0.25, rs_bw=0.55,
        pt_lml=0.5, pt_lml_r=0.5, pt_lml_g=0.15, pt_lml_b=0.15,
        pt_lmh=0.8, pt_lmh_r=0.5, pt_lmh_b=0.0,
        ptl_enable=1, ptl_c=0.05, ptl_m=0.06, ptl_y=0.05,
        ptm_enable=0, ptm_low=0.0, ptm_low_rng=0.5, ptm_low_st=0.5,
        ptm_high=0.0, ptm_high_rng=0.5, ptm_high_st=0.5,
        brl_enable=0, brl=0.0, brl_r=0.0, brl_g=0.0, brl_b=0.0, brl_rng=0.5, brl_st=0.35,
        brlp_enable=1, brlp=-0.5, brlp_r=-1.6, brlp_g=-1.6, brlp_b=-0.8,
        hc_enable=0, hc_r=0.0, hc_r_rng=0.25,
        hs_rgb_enable=0, hs_r=0.0, hs_r_rng=1.0, hs_g=0.0, hs_g_rng=1.0, hs_b=0.0, hs_b_rng=1.0,
        hs_cmy_enable=0, hs_c=0.0, hs_c_rng=1.0, hs_m=0.0, hs_m_rng=1.0, hs_y=0.0, hs_y_rng=1.0,
    )),
]


def inverse_toe_quadratic(x, toe):
    return x if toe == 0.0 else (x + np.sqrt(x * (x + 4.0 * toe))) * 0.5


def compress_toe_cubic(x, m, w, inv=False):
    if m == 1.0:
        return x
    x2 = x * x
    if not inv:
        return x * (x2 + m * w) / (x2 + w)
    p0 = x2 - 3.0 * m * w
    p1 = 2.0 * x2 + 27.0 * w - 9.0 * m * w
    p2 = (np.sqrt(x2 * p1 * p1 - 4.0 * p0 * p0 * p0) * 0.5 + x * p1 * 0.5) ** (1.0 / 3.0)
    return p0 / (3.0 * p2) + p2 / 3.0 + x / 3.0


def contrast_high(x, p, pv, pv_lx):
    x0 = 0.18 * (2.0 ** pv)
    if p == 1.0:
        return x
    o = x0 - x0 / p
    s0 = (x0 ** (1.0 - p)) / p
    x1 = x0 * (2.0 ** pv_lx)
    k1 = p * s0 * (x1 ** p) / x1
    y1 = s0 * (x1 ** p) + o
    safe_x = np.maximum(x, x0)
    mid = s0 * (safe_x ** p) + o
    hi = k1 * (x - x1) + y1
    return np.where(x < x0, x, np.where(x > x1, hi, mid))


def opp(rgb):
    r, g, b = np.moveaxis(rgb, -1, 0)
    return r - b, g - (r + b) * 0.5


def rot(r, g, b, d):
    return np.stack([b - g, r - b, g - r], -1) * d[..., None]


def bake_preset(grid_rec709, name, p):
    tn_con = p["tn_con"]
    tn_sh = p["tn_sh"]
    tn_toe = p["tn_toe"]
    tn_off = p["tn_off"]

    ts_x1 = 2.0 ** (6.0 * tn_sh + 4.0)
    ts_x0 = 0.18 + tn_off
    ts_s0 = inverse_toe_quadratic(0.1, tn_toe)
    ts_p = tn_con / 1.1  # sRGB Display bright surround (tn_su = 2)
    ts_s10 = ts_x0 * (ts_s0 ** (-1.0 / tn_con) - 1.0)
    ts_m1 = 1.0 / ((ts_x1 / (ts_x1 + ts_s10)) ** tn_con)
    ts_m2 = inverse_toe_quadratic(ts_m1, tn_toe)
    ts_s = ts_x0 * ((ts_s0 / ts_m2) ** (-1.0 / tn_con) - 1.0)
    s_lp100 = ts_x0 * (0.1 ** (-1.0 / tn_con) - 1.0)

    rgb = grid_rec709 @ M_REC709_TO_P3D65.T
    rs_sa, rs_rw, rs_bw = p["rs_sa"], p["rs_rw"], p["rs_bw"]
    w = np.array([rs_rw, 1.0 - rs_rw - rs_bw, rs_bw])
    rgb = rgb * (1.0 - rs_sa) + (rgb @ w)[..., None] * rs_sa + tn_off

    tsn = np.linalg.norm(rgb, axis=-1) / np.sqrt(3.0)
    rgb = np.divide(rgb, tsn[..., None], out=np.zeros_like(rgb), where=tsn[..., None] != 0.0)

    a, b = opp(rgb)
    d = np.hypot(a, b) * 0.5
    d = 1.25 * d * d / (d + 0.25)
    h = (np.arctan2(a, b) + np.pi + 1.10714931) % (2.0 * np.pi)

    def ga(o, width=0.66):
        return np.exp(-((np.fmod(h - o + np.pi, 2.0 * np.pi) - np.pi) ** 2) / width)

    ha_r, ha_g, ha_b = ga(0.1), ga(4.3), ga(2.3)
    ha_r_hs, ha_b_hs = ga(-0.4), ga(2.5)
    ha_c, ha_m, ha_y = ga(3.3, 0.5), ga(1.3, 0.5), ga(-1.15, 0.5)

    # Brilliance
    if p["brl_enable"]:
        brl_tsf = (tsn / (tsn + 1.0)) ** (1.0 - p["brl_rng"])
        brl_exf = (p["brl"] + p["brl_r"] * ha_r + p["brl_g"] * ha_g + p["brl_b"] * ha_b) * (d ** (1.0 / p["brl_st"]))
        tsn = tsn * (2.0 ** (brl_exf * np.where(brl_exf < 0.0, brl_tsf, 1.0 - brl_tsf)))

    # Contrast Low
    if p["tn_lcon_enable"]:
        lcon_m = 2.0 ** (-p["tn_lcon"])
        lcon_w = (p["tn_lcon_w"] * 0.25) ** 2
        lcon_sc = compress_toe_cubic(ts_x0, lcon_m, lcon_w, inv=True) / ts_x0
        assert abs(compress_toe_cubic(ts_x0 * lcon_sc, lcon_m, lcon_w, inv=False) - ts_x0) < 1e-12
        tsn = compress_toe_cubic(tsn * lcon_sc, lcon_m, lcon_w, inv=False)

    # Contrast High
    if p["tn_hcon_enable"]:
        tsn = contrast_high(tsn, 2.0 ** p["tn_hcon"], p["tn_hcon_pv"], p["tn_hcon_st"])

    # Hyperbolic Compression (SDR 100 nit: ts_s1 == s_Lp100 -> tsn_pt == tsn_const)
    tsn_pt = (tsn / (tsn + s_lp100)) ** ts_p
    tsn_const = tsn_pt
    tsn_out = (tsn / (tsn + ts_s)) ** ts_p

    # Hue Contrast R
    if p["hc_enable"]:
        hc_ts = 1.0 - tsn_const
        hc_c = (hc_ts * (1.0 - d) + d * (1.0 - hc_ts)) * d * ha_r
        hc_f = p["hc_r"] * (hc_c - 2.0 * hc_c * (hc_ts ** (1.0 / p["hc_r_rng"]))) + 1.0
        rgb[..., 1:] *= hc_f[..., None]

    # Hue Shift RGB & CMY
    if p["hs_rgb_enable"]:
        rgb = rgb + rot(
            ha_r_hs * p["hs_r"] * (tsn_pt ** (1.0 / p["hs_r_rng"])),
            -ha_g * p["hs_g"] * (tsn_pt ** (1.0 / p["hs_g_rng"])),
            -ha_b_hs * p["hs_b"] * (tsn_pt ** (1.0 / p["hs_b_rng"])),
            d,
        )
    if p["hs_cmy_enable"]:
        compl = 1.0 - tsn_pt
        rgb = rgb + rot(
            -ha_c * p["hs_c"] * (compl ** (1.0 / p["hs_c_rng"])),
            ha_m * p["hs_m"] * (compl ** (1.0 / p["hs_m_rng"])),
            ha_y * p["hs_y"] * (compl ** (1.0 / p["hs_y_rng"])),
            d,
        )

    # Purity compression and midrange compensation
    pt_lml_p = 1.0 + 4.0 * (1.0 - tsn_pt) * (
        p["pt_lml"] + p["pt_lml_r"] * ha_r_hs + p["pt_lml_g"] * ha_g + p["pt_lml_b"] * ha_b_hs
    )
    ptf = 1.0 - (tsn_pt ** pt_lml_p)
    pt_lmh_p = (1.0 - d * (p["pt_lmh_r"] * ha_r_hs + p["pt_lmh_b"] * ha_b_hs)) * (1.0 - p["pt_lmh"] * d)
    ptf = ptf ** pt_lmh_p

    if p["ptm_enable"]:
        if p["ptm_low_st"] != 0.0 and p["ptm_low_rng"] != 0.0:
            ptf = ptf * (1.0 + p["ptm_low"] * np.exp(-2.0 * d * d / p["ptm_low_st"]) * ((1.0 - tsn_const) ** (1.0 / p["ptm_low_rng"])))
        if p["ptm_high_st"] != 0.0 and p["ptm_high_rng"] != 0.0:
            ptf = ptf * (1.0 + p["ptm_high"] * np.exp(-2.0 * d * d / p["ptm_high_st"]) * (tsn_pt ** (1.0 / (4.0 * p["ptm_high_rng"]))))

    rgb = 1.0 + (rgb - 1.0) * ptf[..., None]
    rgb = (rgb - (rgb @ w)[..., None] * rs_sa) / (1.0 - rs_sa)

    # Display gamut & creative whitepoint (Rec.709)
    xyz = rgb @ M_P3D65_TO_XYZ.T
    cwp = p["cwp"]
    if cwp != 2:
        cwp_f = (tsn_const ** (2.0 * p["cwp_lm"]))[..., None]
        xyz = (xyz @ CWP_CAT[cwp].T) * cwp_f + xyz * (1.0 - cwp_f)
        rgb = xyz @ M_XYZ_TO_REC709.T
        rgb = rgb * (CWP_NORM_REC709[cwp] * cwp_f + 1.0 - cwp_f)
    else:
        rgb = xyz @ M_XYZ_TO_REC709.T

    # Display post-brilliance and soft gamut bounds
    if p["brlp_enable"]:
        z = np.hypot(*opp(rgb)) * 0.25
        z = 1.1 * z * z / (z + 0.1)
        brlp_m = p["brlp"] + d * (p["brlp_r"] * ha_r + p["brlp_g"] * ha_g + p["brlp_b"] * ha_b)
        rgb = rgb * np.exp2(brlp_m * z * tsn_out)[..., None]

    if p["ptl_enable"]:
        k = np.array([p["ptl_c"], p["ptl_m"], p["ptl_y"]])
        rgb = np.where(rgb > 10.0 * k, rgb, k * np.logaddexp(0.0, rgb / k))

    y = tsn_out * ts_m2
    if tn_toe != 0.0:
        y = y * y / (y + tn_toe)
    rgb = rgb * y[..., None]

    # Sanity checks per look before quantizing the gamma 1/2.2 encoding.
    assert np.isfinite(rgb).all(), f"{name}: non-finite values"
    idx = np.arange(LUT_SIZE)
    neutral = rgb[idx, idx, idx]
    assert np.all(np.diff(neutral[:, 1]) > 0), f"{name}: neutral luma not monotonic"
    if cwp == 2:
        assert np.max(np.ptp(neutral, axis=1)) < 1e-5, f"{name}: D65 neutral drift"
    elif cwp < 2:
        assert neutral[-1, 2] > neutral[-1, 0], f"{name}: cool cwp expected B > R at peak"
    else:
        assert neutral[-1, 0] > neutral[-1, 2], f"{name}: warm cwp expected R > B at peak"
    assert neutral[0].max() < 0.05, f"{name}: black floor too high ({neutral[0].max()})"
    assert neutral[-1].max() >= 0.80, f"{name}: peak too dim ({neutral[-1].max()})"

    return np.rint((rgb.clip(0.0, 1.0) ** (1.0 / 2.2)) * 255.0).astype("uint8")


def main():
    # Log-spaced input lattice, red varies fastest in the raw texture.
    b, g, r = np.indices((LUT_SIZE, LUT_SIZE, LUT_SIZE)) / (LUT_SIZE - 1.0)
    grid_rec709 = (2.0 ** (13.0 * np.stack([r, g, b], -1)) - 1.0) / 64.0

    slices = [bake_preset(grid_rec709, name, params) for name, params in LOOK_PRESETS]
    stacked = np.concatenate(slices, axis=0)
    expected_shape = (LUT_SIZE * len(LOOK_PRESETS), LUT_SIZE, LUT_SIZE, 3)
    assert stacked.shape == expected_shape, f"unexpected shape {stacked.shape}"
    stacked.tofile("shaders/textures/opendrt.dat")
    print(f"Baked {len(LOOK_PRESETS)} OpenDRT v1.1.0 looks -> shaders/textures/opendrt.dat "
          f"({LUT_SIZE}x{LUT_SIZE}x{LUT_SIZE * len(LOOK_PRESETS)} RGB8, {stacked.nbytes} bytes)")


if __name__ == "__main__":
    main()
