# ─── nytorch nn.functional, the rest ─────────────────────────────────────────
# Activations, padding, interpolation, adaptive pooling, transposed
# convolution, fold/unfold, attention, normalisations and losses that
# module.ny's F lacked.  Everything is composed from differentiable
# primitives (matmul against precomputed interpolation / pooling matrices,
# index_select, gather, slice, cat), so gradients are exact and both engines
# give identical numbers.
#
# Resampling (adaptive pooling, bilinear/bicubic/linear interpolation, area)
# is one idea: a separable operator is a small dense matrix per axis, and
# `out = M_h @ x @ M_w^T` is a pair of batched native matmuls - no per-pixel
# loop in Nython, and the backward is the transposed matrices for free.

import "lib/nytorch/tensor.ny"
import "lib/nytorch/torch_ops.ny"
import "lib/nytorch/module.ny"

def _fx_t(x):
    return _t_wrap(x)

# ── activations ─────────────────────────────────────────────────────────────
def _fx_relu6(x, inplace=false):
    return _t_un("relu6", _fx_t(x))

def _fx_selu(x, inplace=false):
    return _t_un("selu", _fx_t(x))

def _fx_celu(x, alpha=1.0, inplace=false):
    return _t_uns("celu", _fx_t(x), float(alpha))

def _fx_softsign(x):
    return _t_un("softsign", _fx_t(x))

def _fx_hardtanh(x, min_val=-1.0, max_val=1.0, inplace=false):
    return _t_clamp(_fx_t(x), float(min_val), float(max_val))

def _fx_hardsigmoid(x, inplace=false):
    return _t_un("hardsigmoid", _fx_t(x))

def _fx_hardswish(x, inplace=false):
    return _t_un("hardswish", _fx_t(x))

def _fx_logsigmoid(x):
    return _t_un("logsigmoid", _fx_t(x))

def _fx_tanhshrink(x):
    return _t_un("tanhshrink", _fx_t(x))

def _fx_threshold(x, threshold, value, inplace=false):
    var t = _fx_t(x)
    return _t_where(_t_bin("gt", t.detach(), Tensor(float(threshold))), t, Tensor(float(value)))

def _fx_hardshrink(x, lambd=0.5):
    return _t_uns("hardshrink", _fx_t(x), float(lambd))

def _fx_softshrink(x, lambd=0.5):
    return _t_uns("softshrink", _fx_t(x), float(lambd))

def _fx_glu(x, dim=-1):
    var t = _fx_t(x)
    var d = _o_dim(dim, len(t.shape))
    var n = t.shape[d]
    if n % 2 != 0:
        raise RuntimeError("Halving dimension must be even, but dimension " + str(d) + " is size " + str(n))
    var a = _t_slice(t, d, 0, n // 2, 1)
    var b = _t_slice(t, d, n // 2, n, 1)
    return _t_bin("mul", a, _t_un("sigmoid", b))

def _fx_softmin(x, dim=-1):
    return _t_softmax(_t_un("neg", _fx_t(x)), dim, false)

def _fx_softplus(x, beta=1.0, threshold=20.0):
    var t = _fx_t(x)
    if beta == 1.0 and threshold == 20.0:
        return _t_un("softplus", t)
    var bx = _t_bin("mul", t, Tensor(float(beta)))
    var sp = _t_bin("div", _t_un("softplus", bx), Tensor(float(beta)))
    return _t_where(_t_bin("gt", bx.detach(), Tensor(float(threshold))), t, sp)

def _fx_prelu(x, weight):
    var t = _fx_t(x)
    var w = _fx_t(weight)
    if len(w.shape) == 1 and w.shape[0] > 1 and len(t.shape) > 1:
        var shp = [1] * len(t.shape)
        shp[1] = w.shape[0]
        w = _t_reshape(w, shp)
    return _t_where(_t_bin("gt", t.detach(), Tensor(0.0)), t, _t_bin("mul", w, t))

def _fx_rrelu(x, lower=0.125, upper=0.3333333333333333, training=false, inplace=false):
    var t = _fx_t(x)
    var slope = (lower + upper) / 2.0
    return _t_uns("leaky_relu", t, slope)

def _fx_gumbel_softmax(logits, tau=1.0, hard=false, eps=0.0000000001, dim=-1):
    var l = _fx_t(logits)
    var u = Tensor(nt_rand(l.shape), false, l.shape)
    var g = _t_un("neg", _t_un("log", _t_un("neg", _t_un("log", _t_bin("add", u, Tensor(float(eps)))))))
    var y = _t_softmax(_t_bin("div", _t_bin("add", l, g), Tensor(float(tau))), dim, false)
    if hard:
        var idx = _t_reduce("argmax", y.detach(), dim, true, 1.0)
        var oh = _o_scatter_t(_o_zeros(y.shape), dim, _o_int(Tensor(idx.data, false, idx.shape)), 1.0, "set")
        return _t_bin("add", _t_bin("sub", oh, y.detach()), y)
    return y

# ── padding ─────────────────────────────────────────────────────────────────
def _fx_pad_axis(t, d, lo, hi, mode, value):
    var n = t.shape[d]
    var r = t
    if lo < 0:
        r = _t_slice(r, d, -lo, r.shape[d], 1)
        lo = 0
    if hi < 0:
        r = _t_slice(r, d, 0, r.shape[d] + hi, 1)
        hi = 0
    if lo == 0 and hi == 0:
        return r
    n = r.shape[d]
    if mode == "constant":
        var parts = []
        if lo > 0:
            var s = list(r.shape)
            s[d] = lo
            parts.append(_o_full(s, float(value)))
        parts.append(r)
        if hi > 0:
            var s2 = list(r.shape)
            s2[d] = hi
            parts.append(_o_full(s2, float(value)))
        return _t_cat(parts, d)
    var idx = []
    var i = 0 - lo
    while i < n + hi:
        var j = i
        if mode == "reflect":
            if lo > n - 1 or hi > n - 1:
                raise RuntimeError("Argument #4: Padding size should be less than the corresponding input dimension, but got: padding (" + str(lo) + ", " + str(hi) + ") at dimension " + str(d) + " of input " + str(r.shape))
            while j < 0 or j >= n:
                if j < 0:
                    j = -j
                if j >= n:
                    j = 2 * (n - 1) - j
        elif mode == "replicate":
            if j < 0:
                j = 0
            if j >= n:
                j = n - 1
        elif mode == "circular":
            j = j % n
        else:
            raise NotImplementedError("pad mode '" + mode + "'")
        idx.append(j)
        i = i + 1
    return _t_index_select(r, d, idx)

def _fx_pad(x, pad, mode="constant", value=none):
    var t = _fx_t(x)
    var p = _o_list(pad)
    if len(p) % 2 != 0:
        raise RuntimeError("Padding length must be divisible by 2")
    var v = 0.0
    if value != none:
        v = value
    var nd = len(t.shape)
    var k = 0
    while k < len(p) // 2:
        var d = nd - 1 - k
        t = _fx_pad_axis(t, d, p[2 * k], p[2 * k + 1], mode, v)
        k = k + 1
    return t

# ── resampling matrices ─────────────────────────────────────────────────────
def _fx_mat(rows, cols, entries):
    # entries: list of [i, j, w]
    var d = [0.0] * (rows * cols)
    var k = 0
    while k < len(entries):
        var e = entries[k]
        d[e[0] * cols + e[1]] = d[e[0] * cols + e[1]] + e[2]
        k = k + 1
    return Tensor(tensor(d), false, [rows, cols])

def _fx_apply_axes(x, mats):
    # x: (..., H, W) or (..., L); mats = [M_h, M_w] or [M_l]
    if len(mats) == 1:
        return _t_matmul(x, _t_permute(mats[0], [1, 0]))
    var y = _t_matmul(mats[0], x)
    return _t_matmul(y, _t_permute(mats[1], [1, 0]))

def _fx_adaptive_avg_mat(n_in, n_out):
    var ent = []
    var i = 0
    while i < n_out:
        var s = (i * n_in) // n_out
        var e = -((-(i + 1) * n_in) // n_out)
        var w = 1.0 / (e - s)
        var j = s
        while j < e:
            ent.append([i, j, w])
            j = j + 1
        i = i + 1
    return _fx_mat(n_out, n_in, ent)

def _fx_out_sizes(out, nd):
    if type(out) == "list" or type(out) == "tuple":
        return [int(v) if v != none else none for v in out]
    return [int(out)] * nd

def _fx_adaptive_avg_pool(x, output_size, nsp):
    var t = _fx_t(x)
    var nd = len(t.shape)
    var sp = t.shape[nd - nsp:]
    var os = _fx_out_sizes(output_size, nsp)
    var mats = []
    var i = 0
    while i < nsp:
        var o = os[i]
        if o == none:
            o = sp[i]
        mats.append(_fx_adaptive_avg_mat(sp[i], o))
        i = i + 1
    return _fx_apply_axes(t, mats)

def _fx_adaptive_avg_pool2d(x, output_size):
    return _fx_adaptive_avg_pool(x, output_size, 2)

def _fx_adaptive_avg_pool1d(x, output_size):
    return _fx_adaptive_avg_pool(x, output_size, 1)

def _fx_adaptive_max_axis(t, d, n_out):
    var n = t.shape[d]
    var outs = []
    var i = 0
    while i < n_out:
        var s = (i * n) // n_out
        var e = -((-(i + 1) * n) // n_out)
        outs.append(_t_reduce("max", _t_slice(t, d, s, e, 1), d, true, 1.0))
        i = i + 1
    return _t_cat(outs, d)

def _fx_adaptive_max_pool2d(x, output_size, return_indices=false):
    var t = _fx_t(x)
    var nd = len(t.shape)
    var os = _fx_out_sizes(output_size, 2)
    var oh = os[0] if os[0] != none else t.shape[nd - 2]
    var ow = os[1] if os[1] != none else t.shape[nd - 1]
    return _fx_adaptive_max_axis(_fx_adaptive_max_axis(t, nd - 2, oh), nd - 1, ow)

def _fx_adaptive_max_pool1d(x, output_size, return_indices=false):
    var t = _fx_t(x)
    var o = int(output_size) if type(output_size) != "list" else int(output_size[0])
    return _fx_adaptive_max_axis(t, len(t.shape) - 1, o)

def _fx_interp_mat(n_in, n_out, mode, align_corners, scale_factor):
    # the 1-d resampling operator (n_out x n_in) of F.interpolate
    var ent = []
    var scale = 0.0
    if align_corners:
        if n_out > 1:
            scale = float(n_in - 1) / (n_out - 1)
    elif scale_factor != none and scale_factor > 0:
        scale = 1.0 / scale_factor
    else:
        scale = float(n_in) / n_out
    var i = 0
    while i < n_out:
        if mode == "nearest" or mode == "nearest-exact":
            var src = 0
            if mode == "nearest":
                src = int(floor(i * scale))
            else:
                src = int(floor((i + 0.5) * scale))
            if src > n_in - 1:
                src = n_in - 1
            ent.append([i, src, 1.0])
        elif mode == "area":
            return _fx_adaptive_avg_mat(n_in, n_out)
        else:
            var real = 0.0
            if align_corners:
                real = scale * i
            else:
                real = scale * (i + 0.5) - 0.5
                if mode == "linear" or mode == "bilinear" or mode == "trilinear":
                    if real < 0:
                        real = 0.0
            if mode == "bicubic":
                var f = floor(real)
                var t = real - f
                var A = -0.75
                var ws = [((A * (t + 1.0) - 5.0 * A) * (t + 1.0) + 8.0 * A) * (t + 1.0) - 4.0 * A, ((A + 2.0) * t - (A + 3.0)) * t * t + 1.0, ((A + 2.0) * (1.0 - t) - (A + 3.0)) * (1.0 - t) * (1.0 - t) + 1.0, ((A * (2.0 - t) - 5.0 * A) * (2.0 - t) + 8.0 * A) * (2.0 - t) - 4.0 * A]
                var k = 0
                while k < 4:
                    var j = int(f) - 1 + k
                    if j < 0:
                        j = 0
                    if j > n_in - 1:
                        j = n_in - 1
                    ent.append([i, j, ws[k]])
                    k = k + 1
            else:
                var i0 = int(floor(real))
                if i0 > n_in - 1:
                    i0 = n_in - 1
                var i1 = i0 + 1
                if i1 > n_in - 1:
                    i1 = n_in - 1
                var l1 = real - i0
                if l1 < 0:
                    l1 = 0.0
                ent.append([i, i0, 1.0 - l1])
                ent.append([i, i1, l1])
        i = i + 1
    return _fx_mat(n_out, n_in, ent)

def _fx_interpolate(x, size=none, scale_factor=none, mode="nearest", align_corners=none, recompute_scale_factor=none, antialias=false):
    var t = _fx_t(x)
    var nd = len(t.shape)
    var nsp = nd - 2
    if mode == "linear" and nsp != 1:
        raise NotImplementedError("interpolate mode 'linear' expects 3-D input")
    var sp = t.shape[2:]
    var outs = []
    var scales = []
    var i = 0
    while i < nsp:
        if size != none:
            if type(size) == "list" or type(size) == "tuple":
                outs.append(int(size[i]))
            else:
                outs.append(int(size))
            scales.append(none)
        else:
            var sf = scale_factor
            if type(scale_factor) == "list" or type(scale_factor) == "tuple":
                sf = scale_factor[i]
            outs.append(int(floor(sp[i] * sf)))
            if recompute_scale_factor:
                scales.append(none)
            else:
                scales.append(float(sf))
        i = i + 1
    var ac = align_corners == true
    var mats = []
    i = 0
    while i < nsp:
        mats.append(_fx_interp_mat(sp[i], outs[i], mode, ac, scales[i]))
        i = i + 1
    if nsp == 1:
        return _fx_apply_axes(t, mats)
    if nsp == 2:
        return _fx_apply_axes(t, mats)
    # 3-d: apply the depth axis through a transpose
    var y = _fx_apply_axes(t, [mats[1], mats[2]])
    var y2 = _t_permute(y, [0, 1, 3, 4, 2])
    y2 = _t_matmul(y2, _t_permute(mats[0], [1, 0]))
    return _t_permute(y2, [0, 1, 4, 2, 3])

def _fx_upsample(x, size=none, scale_factor=none, mode="nearest", align_corners=none):
    return _fx_interpolate(x, size, scale_factor, mode, align_corners)

# ── pixel shuffle / channels ────────────────────────────────────────────────
def _fx_pixel_shuffle(x, r):
    var t = _fx_t(x)
    var s = t.shape
    var nd = len(s)
    var lead = s[0:nd - 3]
    var C = s[nd - 3]
    var H = s[nd - 2]
    var W = s[nd - 1]
    var oc = C // (r * r)
    var v = _t_reshape(t, lead + [oc, r, r, H, W])
    var k = len(lead)
    var order = list(range(k)) + [k, k + 3, k + 1, k + 4, k + 2]
    return _t_reshape(_t_permute(v, order), lead + [oc, H * r, W * r])

def _fx_pixel_unshuffle(x, r):
    var t = _fx_t(x)
    var s = t.shape
    var nd = len(s)
    var lead = s[0:nd - 3]
    var C = s[nd - 3]
    var H = s[nd - 2]
    var W = s[nd - 1]
    var v = _t_reshape(t, lead + [C, H // r, r, W // r, r])
    var k = len(lead)
    var order = list(range(k)) + [k, k + 2, k + 4, k + 1, k + 3]
    return _t_reshape(_t_permute(v, order), lead + [C * r * r, H // r, W // r])

def _fx_channel_shuffle(x, groups):
    var t = _fx_t(x)
    var s = t.shape
    var C = s[1]
    var v = _t_reshape(t, [s[0], groups, C // groups] + s[2:])
    return _t_reshape(_swap01(v), s)

def _swap01(t):
    var order = list(range(len(t.shape)))
    order[1] = 2
    order[2] = 1
    return _t_permute(t, order)

# ── unfold / fold ───────────────────────────────────────────────────────────
def _fx_pair(v):
    if type(v) == "list" or type(v) == "tuple":
        return [int(v[0]), int(v[1])]
    return [int(v), int(v)]

def _fx_unfold_index(H, W, k, dil, pad, st):
    var kh = k[0]
    var kw = k[1]
    var Hp = H + 2 * pad[0]
    var Wp = W + 2 * pad[1]
    var oh = (Hp - dil[0] * (kh - 1) - 1) // st[0] + 1
    var ow = (Wp - dil[1] * (kw - 1) - 1) // st[1] + 1
    var idx = []
    var a = 0
    while a < kh:
        var b = 0
        while b < kw:
            var i = 0
            while i < oh:
                var j = 0
                while j < ow:
                    idx.append((i * st[0] + a * dil[0]) * Wp + (j * st[1] + b * dil[1]))
                    j = j + 1
                i = i + 1
            b = b + 1
        a = a + 1
    return [idx, oh, ow, Hp, Wp]

def _fx_unfold(x, kernel_size, dilation=1, padding=0, stride=1):
    var t = _fx_t(x)
    var batched = len(t.shape) == 4
    if not batched:
        t = _m_unsqueeze(t, 0)
    var N = t.shape[0]
    var C = t.shape[1]
    var k = _fx_pair(kernel_size)
    var info = _fx_unfold_index(t.shape[2], t.shape[3], k, _fx_pair(dilation), _fx_pair(padding), _fx_pair(stride))
    var p = _fx_pad(t, [_fx_pair(padding)[1], _fx_pair(padding)[1], _fx_pair(padding)[0], _fx_pair(padding)[0]])
    var flat = _t_reshape(p, [N, C, info[3] * info[4]])
    var g = _t_index_select(flat, 2, info[0])
    var L = info[1] * info[2]
    var r = _t_reshape(g, [N, C * k[0] * k[1], L])
    if not batched:
        return _m_squeeze(r, 0)
    return r

def _fx_fold(x, output_size, kernel_size, dilation=1, padding=0, stride=1):
    var t = _fx_t(x)
    var batched = len(t.shape) == 3
    if not batched:
        t = _m_unsqueeze(t, 0)
    var os = _fx_pair(output_size)
    var k = _fx_pair(kernel_size)
    var pd = _fx_pair(padding)
    var N = t.shape[0]
    var C = t.shape[1] // (k[0] * k[1])
    var info = _fx_unfold_index(os[0], os[1], k, _fx_pair(dilation), pd, _fx_pair(stride))
    var L = info[1] * info[2]
    if t.shape[2] != L:
        raise RuntimeError("Given output_size=" + str(os) + ", kernel_size=" + str(k) + ", expected size of input's dimension 2 to match the calculated number of sliding blocks " + str(L) + ", but got input.size(2)=" + str(t.shape[2]))
    var src = _t_reshape(t, [N, C, k[0] * k[1] * L])
    var idx = Tensor(tensor([float(v) for v in info[0]]), false, [len(info[0])])
    var ib = _t_expand(_t_reshape(idx, [1, 1, len(info[0])]), [N, C, len(info[0])])
    var base = _o_zeros([N, C, info[3] * info[4]])
    var out = _o_scatter_t(base, 2, _o_int(ib), src, "add")
    out = _t_reshape(out, [N, C, info[3], info[4]])
    if pd[0] > 0:
        out = _t_slice(out, 2, pd[0], info[3] - pd[0], 1)
    if pd[1] > 0:
        out = _t_slice(out, 3, pd[1], info[4] - pd[1], 1)
    if not batched:
        return _m_squeeze(out, 0)
    return out

# ── transposed convolution ──────────────────────────────────────────────────
def _fx_conv_transpose2d(x, weight, bias=none, stride=1, padding=0, output_padding=0, groups=1, dilation=1):
    var t = _fx_t(x)
    var batched = len(t.shape) == 4
    if not batched:
        t = _m_unsqueeze(t, 0)
    var st = _fx_pair(stride)
    var pd = _fx_pair(padding)
    var op = _fx_pair(output_padding)
    var dl = _fx_pair(dilation)
    var ws = weight.shape
    var H = t.shape[2]
    var W = t.shape[3]
    var OH = (H - 1) * st[0] - 2 * pd[0] + dl[0] * (ws[2] - 1) + op[0] + 1
    var OW = (W - 1) * st[1] - 2 * pd[1] + dl[1] * (ws[3] - 1) + op[1] + 1
    var ys = [t.shape[0], ws[1] * groups, OH, OW]
    var zeros = nt_full(ys, 0.0)
    var gg = nt_conv2d_bw(zeros, ys, weight.data, ws, t.data, st, pd, dl, groups, false)
    var out = _t_newn(gg[0], ys, [t, weight])
    if out.requires_grad:
        def _bw(g):
            if t.requires_grad:
                t._acc(nt_conv2d(g, ys, weight.data, ws, none, st, pd, dl, groups)[0])
            if weight.requires_grad:
                weight._acc(nt_conv2d_bw(g, ys, weight.data, ws, t.data, st, pd, dl, groups, false)[1])
        out._bw = _bw
    if bias != none:
        out = _t_bin("add", out, _t_reshape(bias, [1, -1, 1, 1]))
    if not batched:
        return _m_squeeze(out, 0)
    return out

def _fx_conv_transpose1d(x, weight, bias=none, stride=1, padding=0, output_padding=0, groups=1, dilation=1):
    var t = _fx_t(x)
    var batched = len(t.shape) == 3
    if not batched:
        t = _m_unsqueeze(t, 0)
    var w4 = _t_reshape(weight, [weight.shape[0], weight.shape[1], 1, weight.shape[2]])
    var r = _fx_conv_transpose2d(_t_reshape(t, [t.shape[0], t.shape[1], 1, t.shape[2]]), w4, bias, [1, int(stride)], [0, int(padding)], [0, int(output_padding)], groups, [1, int(dilation)])
    r = _t_reshape(r, [r.shape[0], r.shape[1], r.shape[3]])
    if not batched:
        return _m_squeeze(r, 0)
    return r

# ── attention ───────────────────────────────────────────────────────────────
def _fx_sdpa(query, key, value, attn_mask=none, dropout_p=0.0, is_causal=false, scale=none, enable_gqa=false):
    var q = _fx_t(query)
    var k = _fx_t(key)
    var v = _fx_t(value)
    var d = q.shape[len(q.shape) - 1]
    var sc = scale
    if sc == none:
        sc = 1.0 / sqrt(1.0 * d)
    var scores = _t_bin("mul", _t_matmul(q, _t_permute(k, _o_swap_last(len(k.shape)))), Tensor(float(sc)))
    var L = q.shape[len(q.shape) - 2]
    var S = k.shape[len(k.shape) - 2]
    if is_causal:
        var m = _o_tri_mask(L, S, 0, true)
        scores = _t_where(m, scores, Tensor(float("-inf")))
    if attn_mask != none:
        var am = _fx_t(attn_mask)
        if am._dtype == "bool":
            scores = _t_where(am, scores, Tensor(float("-inf")))
        else:
            scores = _t_bin("add", scores, am)
    var w = _t_softmax(scores, -1, false)
    if dropout_p > 0:
        w = _fn_dropout(w, dropout_p, true)
    return _t_matmul(w, v)

def _o_swap_last(nd):
    var order = list(range(nd))
    order[nd - 1] = nd - 2
    order[nd - 2] = nd - 1
    return order

# ── normalisation ───────────────────────────────────────────────────────────
def _fx_group_norm(x, num_groups, weight=none, bias=none, eps=0.00001):
    var t = _fx_t(x)
    var s = t.shape
    var N = s[0]
    var C = s[1]
    var g = _t_reshape(t, [N, num_groups, -1])
    var mu = _t_reduce("mean", g, 2, true, 1.0)
    var var_ = _t_reduce("var", g, 2, true, 0.0)
    var y = _t_bin("div", _t_bin("sub", g, mu), _t_un("sqrt", _t_bin("add", var_, Tensor(float(eps)))))
    y = _t_reshape(y, s)
    var shp = [1, C] + [1] * (len(s) - 2)
    if weight != none:
        y = _t_bin("mul", y, _t_reshape(weight, shp))
    if bias != none:
        y = _t_bin("add", y, _t_reshape(bias, shp))
    return y

def _fx_instance_norm(x, running_mean=none, running_var=none, weight=none, bias=none, use_input_stats=true, momentum=0.1, eps=0.00001):
    var t = _fx_t(x)
    var s = t.shape
    var C = s[1]
    var dims = list(range(2, len(s)))
    var mu = _t_reduce("mean", t, dims, true, 1.0)
    var v = _t_reduce("var", t, dims, true, 0.0)
    var y = _t_bin("div", _t_bin("sub", t, mu), _t_un("sqrt", _t_bin("add", v, Tensor(float(eps)))))
    var shp = [1, C] + [1] * (len(s) - 2)
    if weight != none:
        y = _t_bin("mul", y, _t_reshape(weight, shp))
    if bias != none:
        y = _t_bin("add", y, _t_reshape(bias, shp))
    return y

def _fx_local_response_norm(x, size, alpha=0.0001, beta=0.75, k=1.0):
    var t = _fx_t(x)
    var sq = _t_un("square", t)
    var C = t.shape[1]
    var pre = size // 2
    var post = (size - 1) // 2
    var padded = _fx_pad_axis(sq, 1, pre, post, "constant", 0.0)
    var acc = _t_slice(padded, 1, 0, C, 1)
    var i = 1
    while i < size:
        acc = _t_bin("add", acc, _t_slice(padded, 1, i, i + C, 1))
        i = i + 1
    var div = _t_bin("pow", _t_bin("add", _t_bin("mul", acc, Tensor(float(alpha) / size)), Tensor(float(k))), Tensor(float(beta)))
    return _t_bin("div", t, div)

def _fx_bilinear(x1, x2, weight, bias=none):
    # y_k = x1^T W_k x2 + b_k ;  W: (out, in1, in2)
    var a = _fx_t(x1)
    var b = _fx_t(x2)
    var lead = a.shape[0:len(a.shape) - 1]
    var A = _t_reshape(a, [-1, a.shape[len(a.shape) - 1]])
    var B = _t_reshape(b, [-1, b.shape[len(b.shape) - 1]])
    var out_f = weight.shape[0]
    var cols = []
    var o = 0
    while o < out_f:
        var Wk = _t_reshape(_t_index_select(weight, 0, [o]), [weight.shape[1], weight.shape[2]])
        cols.append(_t_reduce("sum", _t_bin("mul", _t_matmul(A, Wk), B), 1, true, 1.0))
        o = o + 1
    var y = _t_cat(cols, 1)
    if bias != none:
        y = _t_bin("add", y, bias)
    return _t_reshape(y, lead + [out_f])

def _fx_embedding_bag(input, weight, offsets=none, mode="mean", per_sample_weights=none, padding_idx=none):
    var idx = _fx_t(input)
    if len(idx.shape) == 2:
        var rows = []
        var i = 0
        while i < idx.shape[0]:
            var emb = _t_index_select(weight, 0, _o_flat_idx(_m_squeeze(_t_slice(idx, 0, i, i + 1, 1), 0)))
            rows.append(_fx_bag_reduce(emb, mode))
            i = i + 1
        return _t_stack(rows, 0)
    var off = _o_flat_idx(offsets)
    var flat = _o_flat_idx(idx)
    var outs = []
    var b = 0
    while b < len(off):
        var s = off[b]
        var e = len(flat)
        if b + 1 < len(off):
            e = off[b + 1]
        var emb2 = _t_index_select(weight, 0, flat[s:e])
        outs.append(_fx_bag_reduce(emb2, mode))
        b = b + 1
    return _t_stack(outs, 0)

def _fx_bag_reduce(emb, mode):
    if mode == "sum":
        return _t_reduce("sum", emb, 0, false, 1.0)
    if mode == "max":
        return _t_reduce("max", emb, 0, false, 1.0)
    return _t_reduce("mean", emb, 0, false, 1.0)

# ── dropout variants ────────────────────────────────────────────────────────
def _fx_dropout_channels(x, p, training, nsp):
    var t = _fx_t(x)
    if not training or p == 0:
        return t
    var s = t.shape
    var shp = [s[0], s[1]] + [1] * nsp if len(s) == nsp + 2 else [s[0]] + [1] * (len(s) - 1)
    var m = _fn_dropout(Tensor(_t_fix(nt_full(shp, 1.0), shp), false, shp), p, true)
    return _t_bin("mul", t, m)

def _fx_dropout1d(x, p=0.5, training=true, inplace=false):
    return _fx_dropout_channels(x, p, training, 1)

def _fx_dropout2d(x, p=0.5, training=true, inplace=false):
    return _fx_dropout_channels(x, p, training, 2)

def _fx_dropout3d(x, p=0.5, training=true, inplace=false):
    return _fx_dropout_channels(x, p, training, 3)

def _fx_alpha_dropout(x, p=0.5, training=false, inplace=false):
    var t = _fx_t(x)
    if not training or p == 0:
        return t
    var alpha = -1.7580993408473766
    var keep = 1.0 - p
    var a = 1.0 / sqrt(keep + alpha * alpha * keep * p)
    var m = _fn_dropout(Tensor(_t_fix(nt_full(t.shape, 1.0), t.shape), false, t.shape), p, true)
    var mk = _t_bin("gt", m.detach(), Tensor(0.0))
    var kept = _t_where(mk, t, Tensor(alpha))
    return _t_bin("add", _t_bin("mul", kept, Tensor(a)), Tensor(-a * alpha * p))

# ── distances, similarities and the remaining losses ────────────────────────
def _fx_pairwise_distance(x1, x2, p=2.0, eps=0.000001, keepdim=false):
    return _o_pairwise_distance(x1, x2, p, eps, keepdim)

def _fx_cosine_similarity(x1, x2, dim=1, eps=0.00000001):
    return _o_cosine_similarity(x1, x2, dim, eps)

def _fx_reduce(l, reduction):
    if reduction == "mean":
        return _t_reduce("mean", l, none, false, 1.0)
    if reduction == "sum":
        return _t_reduce("sum", l, none, false, 1.0)
    return l

def _fx_margin_ranking_loss(input1, input2, target, margin=0.0, reduction="mean"):
    var l = _t_uns("clamp_min", _t_bin("add", _t_bin("mul", _t_un("neg", _fx_t(target)), _t_bin("sub", _fx_t(input1), _fx_t(input2))), Tensor(float(margin))), 0.0)
    return _fx_reduce(l, reduction)

def _fx_hinge_embedding_loss(input, target, margin=1.0, reduction="mean"):
    var x = _fx_t(input)
    var y = _fx_t(target)
    var pos = _t_where(_t_bin("eq", y.detach(), Tensor(1.0)), x, Tensor(0.0))
    var neg = _t_where(_t_bin("eq", y.detach(), Tensor(-1.0)), _t_uns("clamp_min", _t_bin("sub", Tensor(float(margin)), x), 0.0), Tensor(0.0))
    return _fx_reduce(_t_bin("add", pos, neg), reduction)

def _fx_soft_margin_loss(input, target, reduction="mean"):
    var l = _t_un("log1p", _t_un("exp", _t_un("neg", _t_bin("mul", _fx_t(target), _fx_t(input)))))
    return _fx_reduce(l, reduction)

def _fx_poisson_nll_loss(input, target, log_input=true, full=false, eps=0.00000001, reduction="mean"):
    var x = _fx_t(input)
    var y = _fx_t(target)
    var l = none
    if log_input:
        l = _t_bin("sub", _t_un("exp", x), _t_bin("mul", y, x))
    else:
        l = _t_bin("sub", x, _t_bin("mul", y, _t_un("log", _t_bin("add", x, Tensor(float(eps))))))
    if full:
        var st = _t_bin("add", _t_bin("sub", _t_bin("mul", y, _t_un("log", y)), y), _t_bin("mul", _t_un("log", _t_bin("mul", y, Tensor(6.283185307179586))), Tensor(0.5)))
        l = _t_bin("add", l, _t_where(_t_bin("gt", y.detach(), Tensor(1.0)), st, Tensor(0.0)))
    return _fx_reduce(l, reduction)

def _fx_gaussian_nll_loss(input, target, var, full=false, eps=0.000001, reduction="mean"):
    var x = _fx_t(input)
    var y = _fx_t(target)
    var v = _fx_t(var)
    if len(v.shape) == len(x.shape) - 1:
        v = _m_unsqueeze(v, -1)
    v = _t_uns("clamp_min", v, float(eps))
    var l = _t_bin("mul", _t_bin("add", _t_un("log", v), _t_bin("div", _t_un("square", _t_bin("sub", x, y)), v)), Tensor(0.5))
    if full:
        l = _t_bin("add", l, Tensor(0.9189385332046727))
    return _fx_reduce(l, reduction)

def _fx_cosine_embedding_loss(input1, input2, target, margin=0.0, reduction="mean"):
    var cs = _o_cosine_similarity(input1, input2, -1, 0.00000001)
    var y = _fx_t(target)
    var pos = _t_where(_t_bin("eq", y.detach(), Tensor(1.0)), _t_bin("sub", Tensor(1.0), cs), Tensor(0.0))
    var neg = _t_where(_t_bin("eq", y.detach(), Tensor(-1.0)), _t_uns("clamp_min", _t_bin("sub", cs, Tensor(float(margin))), 0.0), Tensor(0.0))
    return _fx_reduce(_t_bin("add", pos, neg), reduction)

def _fx_triplet_margin_loss(anchor, positive, negative, margin=1.0, p=2.0, eps=0.000001, swap=false, reduction="mean"):
    var dp = _o_pairwise_distance(anchor, positive, p, eps, false)
    var dn = _o_pairwise_distance(anchor, negative, p, eps, false)
    if swap:
        dn = _t_bin("min", dn, _o_pairwise_distance(positive, negative, p, eps, false))
    var l = _t_uns("clamp_min", _t_bin("add", _t_bin("sub", dp, dn), Tensor(float(margin))), 0.0)
    return _fx_reduce(l, reduction)

def _fx_multilabel_soft_margin_loss(input, target, weight=none, reduction="mean"):
    var x = _fx_t(input)
    var y = _fx_t(target)
    var l = _t_un("neg", _t_bin("add", _t_bin("mul", y, _t_un("logsigmoid", x)), _t_bin("mul", _t_bin("sub", Tensor(1.0), y), _t_un("logsigmoid", _t_un("neg", x)))))
    if weight != none:
        l = _t_bin("mul", l, weight)
    l = _t_reduce("mean", l, len(x.shape) - 1, false, 1.0)
    return _fx_reduce(l, reduction)

def _fx_multi_margin_loss(input, target, p=1, margin=1.0, weight=none, reduction="mean"):
    var x = _fx_t(input)
    var batched = len(x.shape) == 2
    if not batched:
        x = _m_unsqueeze(x, 0)
    var tg = _o_int(Tensor(_t_flat(_fx_t(target).data), false, [x.shape[0]]))
    var C = x.shape[1]
    var xy = _o_gather_t(x, 1, _m_unsqueeze(tg, 1))
    var l = _t_uns("clamp_min", _t_bin("add", _t_bin("sub", Tensor(float(margin)), xy), x), 0.0)
    if p == 2:
        l = _t_un("square", l)
    var oh = _o_scatter_t(_o_zeros(x.shape), 1, _m_unsqueeze(tg, 1), 1.0, "set")
    l = _t_where(_t_bin("eq", oh, Tensor(1.0)), Tensor(0.0), l)
    var r = _t_bin("div", _t_reduce("sum", l, 1, false, 1.0), Tensor(float(C)))
    if not batched:
        r = _m_squeeze(r, 0)
    return _fx_reduce(r, reduction)

def _fx_grid_sample(input, grid, mode="bilinear", padding_mode="zeros", align_corners=false):
    var x = _fx_t(input)
    var g = _fx_t(grid)
    var N = x.shape[0]
    var C = x.shape[1]
    var H = x.shape[2]
    var W = x.shape[3]
    var OH = g.shape[1]
    var OW = g.shape[2]
    var gx = _m_squeeze(_t_slice(g, 3, 0, 1, 1), 3)
    var gy = _m_squeeze(_t_slice(g, 3, 1, 2, 1), 3)
    var ix = none
    var iy = none
    if align_corners:
        ix = _t_bin("mul", _t_bin("add", gx, Tensor(1.0)), Tensor((W - 1) / 2.0))
        iy = _t_bin("mul", _t_bin("add", gy, Tensor(1.0)), Tensor((H - 1) / 2.0))
    else:
        ix = _t_bin("sub", _t_bin("mul", _t_bin("add", gx, Tensor(1.0)), Tensor(W / 2.0)), Tensor(0.5))
        iy = _t_bin("sub", _t_bin("mul", _t_bin("add", gy, Tensor(1.0)), Tensor(H / 2.0)), Tensor(0.5))
    var flat = _t_reshape(x, [N, C, H * W])
    def corner(xi, yi):
        # (N, OH, OW) integer coordinates -> values (N, C, OH*OW) and validity
        var inb = _o_bool(_t_bin("mul", _t_bin("mul", _t_bin("ge", xi, Tensor(0.0)), _t_bin("le", xi, Tensor(float(W - 1)))), _t_bin("mul", _t_bin("ge", yi, Tensor(0.0)), _t_bin("le", yi, Tensor(float(H - 1))))))
        var xc = _t_clamp(xi, 0.0, float(W - 1))
        var yc = _t_clamp(yi, 0.0, float(H - 1))
        var lin = _t_bin("add", _t_bin("mul", yc, Tensor(float(W))), xc)
        var li = _o_int(_t_expand(_t_reshape(lin, [N, 1, OH * OW]), [N, C, OH * OW]))
        var v = _o_gather_t(flat, 2, li)
        var m = _t_expand(_t_reshape(inb, [N, 1, OH * OW]), [N, C, OH * OW])
        return _t_bin("mul", v, m)
    if mode == "nearest":
        var r = corner(_t_un("round", ix.detach()), _t_un("round", iy.detach()))
        return _t_reshape(r, [N, C, OH, OW])
    var x0 = _t_un("floor", ix.detach())
    var y0 = _t_un("floor", iy.detach())
    var x1 = _t_bin("add", x0, Tensor(1.0))
    var y1 = _t_bin("add", y0, Tensor(1.0))
    var wx1 = _t_bin("sub", ix, x0)
    var wx0 = _t_bin("sub", Tensor(1.0), wx1)
    var wy1 = _t_bin("sub", iy, y0)
    var wy0 = _t_bin("sub", Tensor(1.0), wy1)
    var res = _o_zeros([N, C, OH * OW])
    var combos = [[x0, y0, wx0, wy0], [x1, y0, wx1, wy0], [x0, y1, wx0, wy1], [x1, y1, wx1, wy1]]
    var k = 0
    while k < 4:
        var cb = combos[k]
        var w = _t_reshape(_t_bin("mul", cb[2], cb[3]), [N, 1, OH * OW])
        res = _t_bin("add", res, _t_bin("mul", corner(cb[0], cb[1]), w))
        k = k + 1
    return _t_reshape(res, [N, C, OH, OW])

def _fx_affine_grid(theta, size, align_corners=false):
    var N = size[0]
    var H = size[2]
    var W = size[3]
    var xs = []
    var ys = []
    var i = 0
    while i < W:
        if align_corners:
            xs.append(-1.0 + 2.0 * i / (W - 1) if W > 1 else 0.0)
        else:
            xs.append((2.0 * i + 1.0) / W - 1.0)
        i = i + 1
    i = 0
    while i < H:
        if align_corners:
            ys.append(-1.0 + 2.0 * i / (H - 1) if H > 1 else 0.0)
        else:
            ys.append((2.0 * i + 1.0) / H - 1.0)
        i = i + 1
    var base = []
    var r = 0
    while r < H:
        var c = 0
        while c < W:
            base.append(xs[c])
            base.append(ys[r])
            base.append(1.0)
            c = c + 1
        r = r + 1
    var B = Tensor(tensor(base), false, [H * W, 3])
    var th = _fx_t(theta)
    var out = _t_matmul(_t_expand(_m_unsqueeze(B, 0), [N, H * W, 3]), _t_permute(th, [0, 2, 1]))
    return _t_reshape(out, [N, H, W, 2])

# ── installation ────────────────────────────────────────────────────────────
def _fx_install():
    var table = {
        "relu6": _fx_relu6, "selu": _fx_selu, "celu": _fx_celu, "softsign": _fx_softsign, "hardtanh": _fx_hardtanh,
        "hardsigmoid": _fx_hardsigmoid, "hardswish": _fx_hardswish, "logsigmoid": _fx_logsigmoid,
        "tanhshrink": _fx_tanhshrink, "threshold": _fx_threshold, "hardshrink": _fx_hardshrink,
        "softshrink": _fx_softshrink, "glu": _fx_glu, "softmin": _fx_softmin, "softplus": _fx_softplus,
        "prelu": _fx_prelu, "rrelu": _fx_rrelu, "gumbel_softmax": _fx_gumbel_softmax, "pad": _fx_pad,
        "adaptive_avg_pool2d": _fx_adaptive_avg_pool2d, "adaptive_avg_pool1d": _fx_adaptive_avg_pool1d,
        "adaptive_max_pool2d": _fx_adaptive_max_pool2d, "adaptive_max_pool1d": _fx_adaptive_max_pool1d,
        "interpolate": _fx_interpolate, "upsample": _fx_upsample, "pixel_shuffle": _fx_pixel_shuffle,
        "pixel_unshuffle": _fx_pixel_unshuffle, "channel_shuffle": _fx_channel_shuffle, "unfold": _fx_unfold,
        "fold": _fx_fold, "conv_transpose2d": _fx_conv_transpose2d, "conv_transpose1d": _fx_conv_transpose1d,
        "scaled_dot_product_attention": _fx_sdpa, "group_norm": _fx_group_norm, "instance_norm": _fx_instance_norm,
        "local_response_norm": _fx_local_response_norm, "bilinear": _fx_bilinear, "embedding_bag": _fx_embedding_bag,
        "dropout1d": _fx_dropout1d, "dropout2d": _fx_dropout2d, "dropout3d": _fx_dropout3d,
        "alpha_dropout": _fx_alpha_dropout, "pairwise_distance": _fx_pairwise_distance,
        "cosine_similarity": _fx_cosine_similarity, "margin_ranking_loss": _fx_margin_ranking_loss,
        "hinge_embedding_loss": _fx_hinge_embedding_loss, "soft_margin_loss": _fx_soft_margin_loss,
        "poisson_nll_loss": _fx_poisson_nll_loss, "gaussian_nll_loss": _fx_gaussian_nll_loss,
        "cosine_embedding_loss": _fx_cosine_embedding_loss, "triplet_margin_loss": _fx_triplet_margin_loss,
        "multilabel_soft_margin_loss": _fx_multilabel_soft_margin_loss, "multi_margin_loss": _fx_multi_margin_loss,
        "grid_sample": _fx_grid_sample, "affine_grid": _fx_affine_grid
    }
    var ks = list(table.keys())
    var i = 0
    while i < len(ks):
        setattr(F, ks[i], table[ks[i]])
        i = i + 1

_fx_install()

# ── 3-d convolution and pooling, composed from the 2-d kernels ──────────────
def _fx_triple(v):
    if type(v) == "list" or type(v) == "tuple":
        return [int(v[0]), int(v[1]), int(v[2])]
    return [int(v), int(v), int(v)]

def _fx_conv3d(x, weight, bias=none, stride=1, padding=0, dilation=1, groups=1):
    var t = _fx_t(x)
    var batched = len(t.shape) == 5
    if not batched:
        t = _m_unsqueeze(t, 0)
    var st = _fx_triple(stride)
    var pd = _fx_triple(padding)
    var dl = _fx_triple(dilation)
    var D = t.shape[2]
    var kd = weight.shape[2]
    var od = (D + 2 * pd[0] - dl[0] * (kd - 1) - 1) // st[0] + 1
    var slices = []
    var o = 0
    while o < od:
        var acc = none
        var k = 0
        while k < kd:
            var src = o * st[0] + k * dl[0] - pd[0]
            if src >= 0 and src < D:
                var xs = _m_squeeze(_t_slice(t, 2, src, src + 1, 1), 2)
                var wk = _m_squeeze(_t_slice(weight, 2, k, k + 1, 1), 2)
                var part = _fn_conv2d(xs, wk, none, [st[1], st[2]], [pd[1], pd[2]], [dl[1], dl[2]], groups)
                if acc == none:
                    acc = part
                else:
                    acc = _t_bin("add", acc, part)
            k = k + 1
        slices.append(acc)
        o = o + 1
    var y = _t_stack(slices, 2)
    if bias != none:
        y = _t_bin("add", y, _t_reshape(bias, [1, -1, 1, 1, 1]))
    if not batched:
        return _m_squeeze(y, 0)
    return y

def _fx_pool3d(x, kernel_size, stride, padding, is_max):
    var t = _fx_t(x)
    var batched = len(t.shape) == 5
    if not batched:
        t = _m_unsqueeze(t, 0)
    var k = _fx_triple(kernel_size)
    var st = k if stride == none else _fx_triple(stride)
    var pd = _fx_triple(padding)
    var N = t.shape[0]
    var C = t.shape[1]
    var D = t.shape[2]
    var H = t.shape[3]
    var W = t.shape[4]
    var flat = _t_reshape(t, [N, C * D, H, W])
    var p2 = none
    if is_max:
        p2 = _fn_max_pool2d(flat, [k[1], k[2]], [st[1], st[2]], [pd[1], pd[2]])
    else:
        p2 = _fn_avg_pool2d(flat, [k[1], k[2]], [st[1], st[2]], [pd[1], pd[2]])
    var OH = p2.shape[2]
    var OW = p2.shape[3]
    var y = _t_reshape(p2, [N, C, D, OH, OW])
    var od = (D + 2 * pd[0] - k[0]) // st[0] + 1
    var outs = []
    var o = 0
    while o < od:
        var lo = o * st[0] - pd[0]
        var parts = []
        var q = 0
        while q < k[0]:
            var s = lo + q
            if s >= 0 and s < D:
                parts.append(_t_slice(y, 2, s, s + 1, 1))
            q = q + 1
        var r = _t_cat(parts, 2)
        if is_max:
            outs.append(_t_reduce("max", r, 2, true, 1.0))
        else:
            outs.append(_t_bin("div", _t_reduce("sum", r, 2, true, 1.0), Tensor(float(k[0]))))
        o = o + 1
    var z = _t_cat(outs, 2)
    if not batched:
        return _m_squeeze(z, 0)
    return z

def _fx_max_pool3d(x, kernel_size, stride=none, padding=0):
    return _fx_pool3d(x, kernel_size, stride, padding, true)

def _fx_avg_pool3d(x, kernel_size, stride=none, padding=0):
    return _fx_pool3d(x, kernel_size, stride, padding, false)

def _fx_install3d():
    F.conv3d = _fx_conv3d
    F.max_pool3d = _fx_max_pool3d
    F.avg_pool3d = _fx_avg_pool3d

_fx_install3d()
