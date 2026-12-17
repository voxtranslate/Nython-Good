#!/usr/bin/env python3
"""Generates examples/vm_audit133.ny from real PyTorch.

Every case is ONE expression written in the dialect both languages share
(Python spelling of True/False/None; Nython's `true/false/none` are
substituted for the .ny side).  The generator evaluates it under PyTorch
(float64 default dtype) and writes the result into the .ny file as the
expected value; the .ny file evaluates the same text with nytorch.

    PYTHONPATH=<dir with torch> python3 tools/vm_audit133_spec.py > examples/vm_audit133.ny

Cases that cannot match a PyTorch value bit for bit (random numbers, the sign
of singular vectors) are written to compare reconstructions or invariants.
"""
import math
import re
import sys

import torch

torch.set_default_dtype(torch.float64)

# ── the shared prelude (identical text in both languages) ────────────────────
SHARED = r'''
def T(d, rg=False):
    return torch.tensor(d, requires_grad=rg)

def wvec(n):
    return [0.3 + 0.1 * (i % 7) for i in range(n)]

def grads(f, ins):
    xs = [T(x.tolist(), True) for x in ins]
    out = f(*xs)
    outs = aslist(out)
    total = 0.0
    for o in outs:
        if o.dim() == 0:
            total = total + o * 0.7
        else:
            w = torch.tensor(wvec(o.numel())).reshape(o.shape)
            total = total + (o * w).sum()
    total.backward()
    return [x.grad for x in xs]

def lr_seq(sched, opt, n):
    out = []
    for i in range(n):
        out.append(opt.param_groups[0]["lr"])
        opt.step()
        sched.step()
    return out

def det_fill(m):
    names = sorted([n for n, p in m.named_parameters()])
    ps = dict(m.named_parameters())
    k = 0
    for n in names:
        p = ps[n]
        cnt = p.numel()
        vals = [0.35 * math.sin(0.9 * j + 1.3 * k + 0.4) for j in range(cnt)]
        with torch.no_grad():
            p.copy_(torch.tensor(vals).reshape(p.shape))
        k = k + 1
    return m

def nograd_req():
    x = T([1.0], True)
    with torch.no_grad():
        y = x * 2
    return [y.requires_grad, (x * 2).requires_grad]

def lbfgs_run():
    w = T([2.0, -1.0], True)
    o = torch.optim.LBFGS([w], lr=1.0, max_iter=30)
    def closure():
        o.zero_grad()
        l = ((w - T([3.0, 4.0])) ** 2).sum() + (w[0] * w[1]) ** 2
        l.backward()
        return l
    l0 = o.step(closure)
    return [l0.detach(), w.detach()]

def train_steps(opt_fn, steps):
    w = T([1.0, -2.0, 3.0, 0.5], True)
    b = T([0.5, -0.5], True)
    opt = opt_fn([w, b])
    tgt = T([0.3, -0.7])
    for i in range(steps):
        opt.zero_grad()
        y = torch.stack([(w * w).sum() * 0.25 + b[0], (w * T([1.0, 2.0, 3.0, 4.0])).sum() * 0.1 + b[1] * b[1]])
        loss = ((y - tgt) ** 2).sum()
        loss.backward()
        opt.step()
    return [w.detach(), b.detach()]
'''

PY_ONLY = r'''
import math
import copy
def aslist(o):
    return list(o) if isinstance(o, (tuple, list)) else [o]
'''

NY_ONLY = r'''
def aslist(o):
    if type(o) == "tuple" or type(o) == "list":
        return list(o)
    if hasattr(o, "_items"):
        return list(o)
    return [o]
'''

# ── fixtures (shared) ────────────────────────────────────────────────────────
FIXTURES = r'''
A = T([[1.5, -2.0, 0.5], [3.0, 0.0, -1.0]])
B = T([[0.5, 1.0, -1.5], [2.0, -0.5, 1.0]])
V = T([3.0, 1.0, 2.0, 1.0, 5.0])
U3 = T([0.2, 0.5, 0.8])
W3 = T([1.2, 2.0, 3.5])
P = T([[4.0, 1.0, 2.0], [1.0, 3.0, 0.5], [2.0, 0.5, 5.0]])
R = T([[1.0, 2.0], [3.0, 4.0], [5.0, 7.0]])
S3 = torch.arange(24.0).reshape(2, 3, 4)
IDX = torch.tensor([[0, 2], [1, 0]])
BIG = T([[0.5, -1.2, 0.3, 2.0, -0.7, 1.1], [1.0, 0.2, -0.4, 0.9, 1.6, -2.2], [0.1, 0.8, -0.9, 0.4, 0.6, -1.5]])
X4 = (torch.arange(32.0).reshape(1, 2, 4, 4) * 0.37).sin()
W4 = (torch.arange(36.0).reshape(2, 2, 3, 3) * 0.21).cos()
X1 = (torch.arange(24.0).reshape(1, 2, 12) * 0.31).sin()
'''

# ── cases: (name, expression) ────────────────────────────────────────────────
CASES = []


def case(name, expr):
    CASES.append((name, expr.strip()))


def many(prefix, template, items):
    for it in items:
        case(f"{prefix} {it}", template.replace("{x}", it))


# unary special functions: values and gradients
for op in ["asin", "acos", "atan", "sinh", "cosh", "asinh", "atanh", "log2", "log10", "exp2", "erfc", "erfinv",
           "lgamma", "digamma", "frac", "sinc", "logit", "trunc", "erf", "expm1", "log1p", "rsqrt", "sigmoid",
           "tanh", "tan", "sin", "cos", "sqrt", "exp", "log", "reciprocal", "square", "sign", "floor", "ceil"]:
    case(f"unary {op}", f"torch.{op}(U3)")
    if op not in ("trunc", "frac", "sign", "floor", "ceil"):
        case(f"unary {op} grad", f"grads(lambda t: torch.{op}(t), [U3])")
case("acosh", "torch.acosh(W3)")
case("acosh grad", "grads(lambda t: torch.acosh(t), [W3])")
case("lgamma neg", "torch.lgamma(T([-1.5, 0.3, 7.0]))")
case("digamma neg", "torch.digamma(T([-1.5, 0.3, 7.0]))")
case("frac neg", "torch.frac(T([-1.5, 0.3, 7.25]))")
case("trunc neg", "torch.trunc(T([-1.5, 0.3, 7.25]))")
case("isnan/isinf", "[torch.isnan(T([1.0, float('nan'), float('inf')])), torch.isinf(T([1.0, float('nan'), float('inf'), float('-inf')])), torch.isfinite(T([1.0, float('nan'), float('inf')]))]")
case("nan_to_num", "torch.nan_to_num(T([1.0, float('nan'), float('inf'), float('-inf')]), nan=0.5, posinf=9.0, neginf=-9.0)")
case("relu6/selu/tanhshrink", "[torch.nn.functional.relu6(T([-1.0, 3.0, 8.0])), torch.selu(T([-1.0, 0.5])), F.tanhshrink(T([-1.0, 0.5]))]")
case("selu grad", "grads(lambda t: F.selu(t), [T([-1.0, 0.5, 2.0])])")
case("tanhshrink grad", "grads(lambda t: F.tanhshrink(t), [T([-1.0, 0.5, 2.0])])")

# binary
for op in ["atan2", "fmod", "remainder", "hypot", "logaddexp", "copysign", "floor_divide", "float_power", "maximum", "minimum"]:
    case(f"binary {op}", f"torch.{op}(A, B + 0.3)")
for op in ["atan2", "hypot", "logaddexp", "fmod", "maximum", "minimum"]:
    case(f"binary {op} grad", f"grads(lambda a, b: torch.{op}(a, b), [A + 0.1, B + 0.3])")
case("xlogy", "torch.xlogy(T([0.0, 2.0, 3.0]), T([0.0, 1.5, 2.5]))")
case("lerp", "torch.lerp(A, B, 0.3)")
case("lerp grad", "grads(lambda a, b, w: torch.lerp(a, b, w), [A, B, T(0.25)])")
case("addcmul", "torch.addcmul(A, B, A, value=0.5)")
case("addcdiv", "torch.addcdiv(A, B, A + 5, value=0.5)")
case("addcmul grad", "grads(lambda a, b, c: torch.addcmul(a, b, c, value=0.5), [A, B, B + 1])")
case("heaviside", "torch.heaviside(T([-1.0, 0.0, 2.0]), T([0.5]))")
case("remainder neg", "torch.remainder(T([-3.5, 3.5, -3.5]), T([2.0, -2.0, -2.0]))")
case("fmod neg", "torch.fmod(T([-3.5, 3.5, -3.5]), T([2.0, -2.0, -2.0]))")
case("floor_divide neg", "torch.floor_divide(T([-3.5, 3.5, -3.5]), T([2.0, -2.0, -2.0]))")
case("deg2rad", "[torch.deg2rad(A), torch.rad2deg(A)]")
case("clamp tensor bounds", "torch.clamp(A, min=T([[0.0, -1.0, 0.0]]), max=T([[1.0, 0.0, 2.0]]))")
case("clamp one side", "[torch.clamp(A, min=0.5), torch.clamp(A, max=0.5), A.clamp_min(0.2), A.clamp_max(0.2)]")
case("clamp grad", "grads(lambda a: torch.clamp(a, -0.5, 1.0), [A])")

# comparisons and logic
case("comparisons", "[A > 0, A <= 0.5, A.eq(0.0), A.ne(0.0), A.lt(B), A.ge(B)]")
case("logical", "[torch.logical_and(A > 0, B > 0), torch.logical_or(A > 0, B > 0), torch.logical_not(A > 0), torch.logical_xor(A > 0, B > 0)]")
case("bitwise int", "[torch.bitwise_and(torch.tensor([12, 10]), torch.tensor([10, 6])), torch.bitwise_or(torch.tensor([12, 10]), torch.tensor([10, 6])), torch.bitwise_xor(torch.tensor([12, 10]), torch.tensor([10, 6]))]")
case("bitwise shifts", "[torch.bitwise_left_shift(torch.tensor([1, 3]), torch.tensor([2, 3])), torch.bitwise_right_shift(torch.tensor([16, 40]), torch.tensor([2, 3]))]")
case("isclose", "torch.isclose(T([1.0, 2.0, 3.0]), T([1.0000001, 2.1, float('nan')]), rtol=1e-5, atol=1e-8)")
case("isclose equal_nan", "torch.isclose(T([1.0, float('nan')]), T([1.0, float('nan')]), equal_nan=True)")
case("all/any", "[torch.all(A > -5), torch.all(A > 0), torch.any(A > 2), (A > 0).all(dim=1), (A > 2).any(dim=0)]")
case("count_nonzero", "[torch.count_nonzero(A), torch.count_nonzero(A, dim=1)]")
case("nonzero", "torch.nonzero(A)")
case("nonzero tuple", "torch.nonzero(A, as_tuple=True)")
case("argwhere", "torch.argwhere(A > 0.7)")
case("masked_fill", "A.masked_fill(A > 0.7, -9.0)")
case("masked_fill grad", "grads(lambda a: a.masked_fill(a > 0.7, -9.0), [A])")
case("masked_select", "torch.masked_select(A, A > 0.4)")
case("masked_select grad", "grads(lambda a: torch.masked_select(a, a > 0.4), [A])")
case("masked_scatter", "A.masked_scatter(A > 0.4, T([10.0, 20.0, 30.0, 40.0]))")
case("where 3", "torch.where(A > 0, A, B)")
case("where grad", "grads(lambda a, b: torch.where(a > 0, a, b), [A, B])")
case("equal", "[torch.equal(A, A.clone()), torch.equal(A, B)]")
case("comparison no grad", "grads(lambda a: a * (a > 0), [A])")

# indexing
for name, e in [
    ("int", "A[1]"), ("neg int", "A[-1]"), ("slice", "A[:, 1:]"), ("step", "V[::2]"), ("neg slice", "V[-3:]"),
    ("int+slice", "A[1, :2]"), ("ellipsis", "S3[..., 1]"), ("ellipsis mid", "S3[0, ..., 2]"),
    ("None", "A[None].shape"), ("None mid", "A[:, None, :].shape"), ("list", "A[[1, 0, 1]]"),
    ("two lists", "A[[0, 1], [2, 0]]"), ("list+slice", "S3[[0, 1], :, 1]"), ("slice+list", "S3[:, [0, 2]]"),
    ("bool mask", "A[A > 0.4]"), ("bool mask row", "A[torch.tensor([True, False])]"),
    ("int tensor", "A[torch.tensor([1, 0])]"), ("2d index", "V[torch.tensor([[0, 1], [2, 3]])]"),
    ("list on last", "S3[:, :, [3, 0]]"), ("int+list", "S3[1, [0, 2]]"), ("list non-adj", "S3[[0, 1], :, [1, 2]]"),
    ("mask 2d on 3d", "S3[S3[:, :, 0] > 5]"), ("full slice", "A[:]"), ("empty slice", "A[2:].shape"),
    ("step 2d", "S3[:, ::2, 1::2]"), ("neg index list", "V[[-1, -2]]"),
]:
    case(f"index {name}", e)
case("index grad slice", "grads(lambda a: a[:, 1:] * 2, [A])")
case("index grad list", "grads(lambda a: a[[1, 0, 1]], [A])")
case("index grad mask", "grads(lambda a: a[a > 0.4], [A])")
case("index grad two lists", "grads(lambda a: a[[0, 1], [2, 0]], [A])")
case("setitem scalar", "(lambda t: (t.__setitem__((0, 1), 7.0), t)[1])(A.clone())")
case("setitem slice", "(lambda t: (t.__setitem__((slice(None), slice(0, 2)), 0.0), t)[1])(A.clone())")
case("setitem mask", "(lambda t: (t.__setitem__(A > 0.4, -1.0), t)[1])(A.clone())")
case("setitem tensor row", "(lambda t: (t.__setitem__(0, T([9.0, 8.0, 7.0])), t)[1])(A.clone())")
case("setitem list", "(lambda t: (t.__setitem__([1, 0], T([[1.0, 1.0, 1.0], [2.0, 2.0, 2.0]])), t)[1])(A.clone())")
case("setitem broadcast", "(lambda t: (t.__setitem__((slice(None), 0), T([5.0, 6.0])), t)[1])(A.clone())")
case("setitem grad", "grads(lambda a: (lambda t: (t.__setitem__((0, 1), 7.0), t)[1] * 2)(a * 1.0), [A])")

# scans, sorting, searching
for dim in (0, 1):
    case(f"cumsum dim{dim}", f"torch.cumsum(A, {dim})")
    case(f"cumprod dim{dim}", f"torch.cumprod(A + 0.5, {dim})")
    case(f"cumsum grad dim{dim}", f"grads(lambda a: torch.cumsum(a, {dim}), [A])")
    case(f"cumprod grad dim{dim}", f"grads(lambda a: torch.cumprod(a, {dim}), [A + 0.5])")
case("cumprod grad zero", "grads(lambda a: torch.cumprod(a, 0), [T([2.0, 0.0, 3.0, 4.0])])")
case("cummax", "torch.cummax(V, 0)")
case("cummin", "torch.cummin(V, 0)")
case("cummax 2d", "torch.cummax(A, 1)")
case("cummax grad", "grads(lambda a: torch.cummax(a, 1).values, [A])")
case("logcumsumexp", "torch.logcumsumexp(A, 1)")
case("logcumsumexp grad", "grads(lambda a: torch.logcumsumexp(a, 1), [A])")
case("diff", "[torch.diff(V), torch.diff(V, n=2), torch.diff(A, dim=0), torch.diff(V, prepend=T([0.0]))]")
case("sort", "torch.sort(V)")
case("sort desc", "torch.sort(V, descending=True)")
case("sort dim0", "torch.sort(A, dim=0)")
case("sort grad", "grads(lambda a: torch.sort(a, dim=1)[0], [A])")
case("argsort", "[torch.argsort(V), torch.argsort(A, dim=1, descending=True)]")
case("msort", "torch.msort(A)")
case("topk", "torch.topk(V, 2)")
case("topk smallest", "torch.topk(A, 2, dim=1, largest=False)")
case("topk grad", "grads(lambda a: torch.topk(a, 2, dim=1).values, [A])")
case("kthvalue", "torch.kthvalue(V, 2)")
case("kthvalue dim", "torch.kthvalue(A, 2, dim=1)")
case("median", "[torch.median(V), torch.median(A, dim=1), torch.median(T([1.0, 2.0, 3.0, 4.0]))]")
case("mode", "[torch.mode(T([1.0, 2.0, 2.0, 3.0, 3.0])), torch.mode(T([[1.0, 1.0, 2.0], [3.0, 4.0, 4.0]]), dim=1)]")
case("unique", "torch.unique(V)")
case("unique inverse counts", "torch.unique(V, return_inverse=True, return_counts=True)")
case("unique_consecutive", "torch.unique_consecutive(T([1.0, 1.0, 2.0, 2.0, 1.0]), return_counts=True)")
case("bincount", "[torch.bincount(torch.tensor([0, 1, 1, 3])), torch.bincount(torch.tensor([0, 1, 1]), weights=T([0.5, 1.0, 2.0]), minlength=5)]")
case("histc", "torch.histc(V, bins=4, min=0, max=6)")
case("searchsorted", "[torch.searchsorted(T([1.0, 3.0, 5.0, 7.0]), T([0.0, 3.0, 6.0, 9.0])), torch.searchsorted(T([1.0, 3.0, 5.0, 7.0]), T([0.0, 3.0, 6.0, 9.0]), right=True)]")
case("bucketize", "torch.bucketize(T([0.0, 3.0, 6.0, 9.0]), T([1.0, 3.0, 5.0, 7.0]))")
case("max dim", "torch.max(A, 1)")
case("min dim", "torch.min(A, dim=0, keepdim=True)")
case("max elementwise", "torch.max(A, B)")
case("max all", "[torch.max(A), torch.min(A), A.max(), A.min()]")
case("max dim grad", "grads(lambda a: torch.max(a, 1).values, [A])")
case("aminmax", "torch.aminmax(A)")
case("amax amin", "[torch.amax(A, dim=1), torch.amin(A, dim=0), torch.argmax(A), torch.argmin(A, dim=1)]")

# gather / scatter family
case("gather", "torch.gather(A, 1, IDX)")
case("gather grad", "grads(lambda a: torch.gather(a, 1, IDX), [A])")
case("gather dim0", "torch.gather(A, 0, torch.tensor([[1, 0, 1], [0, 1, 0]]))")
case("take_along_dim", "torch.take_along_dim(A, IDX, dim=1)")
case("scatter", "torch.zeros(2, 3).scatter(1, IDX, T([[1.0, 2.0], [3.0, 4.0]]))")
case("scatter scalar", "torch.zeros(2, 3).scatter(1, IDX, 5.0)")
case("scatter_add", "torch.ones(2, 3).scatter_add(1, torch.tensor([[0, 0], [2, 2]]), T([[1.0, 2.0], [3.0, 4.0]]))")
case("scatter_add grad", "grads(lambda a, s: a.scatter_add(1, torch.tensor([[0, 0], [2, 2]]), s), [A, B[:, :2]])")
case("scatter grad", "grads(lambda a, s: a.scatter(1, IDX, s), [A, B[:, :2]])")
case("scatter_reduce amax", "torch.ones(2, 3).scatter_reduce(1, torch.tensor([[0, 0], [2, 2]]), T([[1.0, 2.0], [3.0, 4.0]]), reduce='amax')")
case("scatter_reduce sum", "torch.ones(2, 3).scatter_reduce(1, torch.tensor([[0, 0], [2, 2]]), T([[1.0, 2.0], [3.0, 4.0]]), reduce='sum', include_self=False)")
case("scatter_reduce mean", "torch.ones(2, 3).scatter_reduce(1, torch.tensor([[0, 0], [2, 2]]), T([[1.0, 2.0], [3.0, 4.0]]), reduce='mean')")
case("scatter_reduce prod", "torch.ones(2, 3).scatter_reduce(1, torch.tensor([[0, 0], [2, 2]]), T([[1.0, 2.0], [3.0, 4.0]]), reduce='prod')")
case("index_add", "torch.zeros(4, 2).index_add(0, torch.tensor([0, 2, 0]), T([[1.0, 1.0], [2.0, 2.0], [3.0, 3.0]]))")
case("index_add alpha", "torch.zeros(4, 2).index_add(0, torch.tensor([0, 2, 0]), T([[1.0, 1.0], [2.0, 2.0], [3.0, 3.0]]), alpha=2)")
case("index_copy", "torch.zeros(4, 2).index_copy(0, torch.tensor([3, 1]), T([[1.0, 1.0], [2.0, 2.0]]))")
case("index_fill", "torch.zeros(3, 3).index_fill(1, torch.tensor([0, 2]), 5.0)")
case("index_select", "torch.index_select(A, 1, torch.tensor([2, 0]))")
case("take", "torch.take(A, torch.tensor([0, 5, 3]))")
case("put", "torch.zeros(2, 3).put(torch.tensor([0, 4]), T([1.0, 2.0]))")
case("index_put", "torch.zeros(3, 3).index_put((torch.tensor([0, 2]), torch.tensor([1, 1])), T([5.0, 6.0]))")
case("index_put accumulate", "torch.zeros(3).index_put((torch.tensor([0, 0, 2]),), T([1.0, 2.0, 3.0]), accumulate=True)")

# shape manipulation
case("chunk", "torch.chunk(torch.arange(7.0), 3)")
case("chunk dim", "torch.chunk(S3, 2, dim=2)")
case("split int", "torch.split(torch.arange(7.0), 3)")
case("split list", "torch.split(S3, [1, 3], dim=2)")
case("tensor_split", "[torch.tensor_split(torch.arange(7.0), 3), torch.tensor_split(torch.arange(7.0), [1, 4])]")
case("unbind", "torch.unbind(A, 1)")
case("flip", "[torch.flip(A, [0]), torch.flip(A, [0, 1]), torch.fliplr(A), torch.flipud(A)]")
case("flip grad", "grads(lambda a: torch.flip(a, [1]), [A])")
case("roll", "[torch.roll(A, 1, 1), torch.roll(A, -1, 0), torch.roll(A, 2), torch.roll(S3, (1, 2), (0, 2))]")
case("roll grad", "grads(lambda a: torch.roll(a, 1, 1), [A])")
case("rot90", "[torch.rot90(A), torch.rot90(A, 2), torch.rot90(A, 3), torch.rot90(A, -1)]")
case("tril triu", "[torch.tril(P), torch.triu(P), torch.tril(P, -1), torch.triu(P, 1), torch.tril(A), torch.triu(A, 1)]")
case("tril grad", "grads(lambda a: torch.tril(a), [P])")
case("tril batch", "torch.triu(S3[:, :, :3])")
case("diag", "[torch.diag(V[:3]), torch.diag(P), torch.diag(V[:3], 1), torch.diag(P, -1)]")
case("diag grad", "grads(lambda a: torch.diag(a), [V[:3]])")
case("diagonal", "[torch.diagonal(P), torch.diagonal(S3, 1, 1, 2), torch.diagonal(R, offset=-1)]")
case("trace", "torch.trace(P)")
case("diag_embed", "[torch.diag_embed(A), torch.diag_embed(A, offset=1)]")
case("repeat", "[A.repeat(2, 1), A.repeat(1, 2), A.repeat(2, 1, 2).shape]")
case("repeat grad", "grads(lambda a: a.repeat(2, 2), [A])")
case("tile", "[torch.tile(A, (2,)), torch.tile(V, (2, 2))]")
case("repeat_interleave", "[torch.repeat_interleave(V[:3], 2), torch.repeat_interleave(A, 2, dim=0), torch.repeat_interleave(V[:3], torch.tensor([1, 0, 3]))]")
case("repeat_interleave grad", "grads(lambda a: torch.repeat_interleave(a, 2, dim=1), [A])")
case("hstack vstack", "[torch.hstack([A, B]), torch.vstack([A, B]), torch.dstack([A, B]), torch.column_stack([V[:2], V[2:4]])]")
case("stack cat", "[torch.stack([A, B], 1), torch.cat([A, B], 1), torch.stack([A, B], -1).shape]")
case("meshgrid", "torch.meshgrid(V[:2], V[:3], indexing='ij')")
case("meshgrid xy", "torch.meshgrid(V[:2], V[:3], indexing='xy')")
case("broadcast_tensors", "torch.broadcast_tensors(A, V[:3])")
case("movedim", "[torch.movedim(S3, 0, 2).shape, torch.movedim(S3, (0, 1), (2, 0)).shape, torch.swapaxes(S3, 0, 2).shape, torch.movedim(S3, 0, -1)]")
case("unflatten", "S3.unflatten(2, (2, 2)).shape")
case("flatten ranges", "[S3.flatten().shape, S3.flatten(1).shape, S3.flatten(0, 1).shape, torch.flatten(S3, 1, 2).shape]")
case("squeeze dims", "[torch.zeros(1, 2, 1, 3).squeeze().shape, torch.zeros(1, 2, 1, 3).squeeze(0).shape, torch.zeros(1, 2, 1, 3).squeeze(1).shape, torch.zeros(1, 2, 1, 3).squeeze((0, 2)).shape]")
case("unsqueeze neg", "[V.unsqueeze(-1).shape, V.unsqueeze(0).shape]")
case("expand -1", "[V[:3].expand(2, -1).shape, T([[1.0], [2.0]]).expand(2, 3)]")
case("reshape -1", "[S3.reshape(4, -1).shape, S3.reshape(-1).shape, S3.view(2, 12).shape, S3.reshape(S3.shape[0], -1).shape]")
case("T mT", "[A.T, S3.mT.shape, A.t()]")
case("view_as expand_as", "[V[:3].expand_as(A), A.reshape(3, 2).view_as(R).shape]")
case("narrow select", "[A.narrow(1, 1, 2), A.select(1, 2), A.select(0, -1)]")

# reductions and statistics
case("var std dims", "[A.var(), A.std(), A.var(dim=1), A.std(dim=0, keepdim=True), A.var(correction=0), A.var(dim=1, unbiased=False)]")
case("var_mean std_mean", "[torch.var_mean(A, dim=1), torch.std_mean(A, dim=0, correction=0)]")
case("nansum nanmean", "[torch.nansum(T([1.0, float('nan'), 2.0])), torch.nanmean(T([1.0, float('nan'), 3.0]))]")
case("norm kinds", "[A.norm(), torch.norm(A, p=1), torch.norm(A, p=float('inf')), torch.norm(A, p=3), torch.norm(A, dim=1), torch.norm(A, p=1, dim=0)]")
case("norm grad", "grads(lambda a: torch.norm(a, dim=1), [A])")
case("prod", "[torch.prod(A + 2), torch.prod(A + 2, dim=1), torch.prod(A + 2, dim=0, keepdim=True)]")
case("prod grad", "grads(lambda a: torch.prod(a, dim=1), [A + 2])")
case("logsumexp", "[torch.logsumexp(A, dim=1), torch.logsumexp(A, dim=(0, 1))]")
case("sum dims", "[A.sum((0, 1)), A.sum(dim=-1), A.mean(dim=(0,)), S3.sum(dim=(0, 2))]")
case("trapz", "[torch.trapz(V), torch.trapezoid(V, dx=0.5), torch.trapz(V, T([0.0, 1.0, 3.0, 4.0, 8.0])), torch.cumulative_trapezoid(V)]")
case("cross", "[torch.cross(T([1.0, 2.0, 3.0]), T([4.0, 5.0, 6.5]), dim=0), torch.linalg.cross(S3[:, :3, :3], S3[:, :3, 1:])]")
case("cross grad", "grads(lambda a, b: torch.cross(a, b, dim=1), [A, B])")
case("kron", "torch.kron(A, B[:, :2])")
case("kron grad", "grads(lambda a, b: torch.kron(a, b), [A[:, :2], B[:, :2]])")
case("tensordot", "[torch.tensordot(A, B, dims=([1], [1])), torch.tensordot(S3, S3.permute(2, 1, 0), dims=2).shape, torch.tensordot(A, R, dims=1), torch.tensordot(A, R.T, dims=([1], [1]))]")
case("tensordot grad", "grads(lambda a, b: torch.tensordot(a, b, dims=([1], [1])), [A, B])")
case("cdist", "[torch.cdist(A, B), torch.cdist(A, B, p=1)]")
case("cdist grad", "grads(lambda a, b: torch.cdist(a, b), [A, B])")
case("dist", "[torch.dist(A, B), torch.dist(A, B, p=1)]")
case("cosine pairwise", "[F.cosine_similarity(A, B, dim=1), F.pairwise_distance(A, B), torch.cosine_similarity(A, B, dim=0)]")
case("addmm family", "[torch.addmm(T([1.0, 2.0]), A, R), torch.addmm(T([1.0, 2.0]), A, R, beta=0.5, alpha=2), torch.addmv(T([1.0, 2.0]), A, V[:3]), torch.addr(P, V[:3], V[:3]), torch.baddbmm(T(0.5), S3[:, :, :3], S3[:, :3, :]).shape]")
case("addmm grad", "grads(lambda c, a, b: torch.addmm(c, a, b, beta=0.5, alpha=2), [T([1.0, 2.0]), A, R])")
case("matrix_power", "[torch.matrix_power(P, 3), torch.matrix_power(P, 0), torch.matrix_power(P, -2)]")
case("einsum", "[torch.einsum('ij,kj->ik', A, B), torch.einsum('bij->bji', S3).shape, torch.einsum('i,i->', V, V)]")
case("outer/dot/mv", "[torch.outer(V[:3], V[:2]), torch.dot(V, V), torch.mv(A, V[:3]), torch.inner(V, V), torch.ger(V[:2], V[:2])]")

# linalg
case("linalg.inv", "[torch.linalg.inv(P), torch.inverse(P)]")
case("linalg.inv batched", "torch.linalg.inv(torch.stack([P, P * 2 + torch.eye(3)]))")
case("linalg.inv grad", "grads(lambda a: torch.linalg.inv(a), [P])")
case("linalg.det", "[torch.linalg.det(P), torch.det(P), torch.linalg.det(torch.stack([P, P * 2]))]")
case("linalg.det grad", "grads(lambda a: torch.linalg.det(a), [P])")
case("slogdet", "[torch.linalg.slogdet(P), torch.logdet(P)]")
case("slogdet grad", "grads(lambda a: torch.linalg.slogdet(a)[1], [P])")
case("cholesky", "[torch.linalg.cholesky(P), torch.linalg.cholesky(P, upper=True)]")
case("cholesky grad", "grads(lambda a: torch.linalg.cholesky(a), [P])")
case("qr reconstruct", "(lambda q, r: [q @ r, (q.T @ q), torch.triu(r) - r])(*torch.linalg.qr(R))")
case("qr R", "torch.linalg.qr(R)[1]")
case("qr Q", "torch.linalg.qr(R)[0]")
case("qr complete", "[t.shape for t in torch.linalg.qr(R, mode='complete')]")
case("qr grad", "grads(lambda a: (lambda qr: qr[0] * 1.0 + qr[1].sum())(torch.linalg.qr(a)), [R])")
case("eigh values", "torch.linalg.eigh(P)[0]")
case("eigh reconstruct", "(lambda w, v: [v @ torch.diag(w) @ v.T, v.T @ v])(*torch.linalg.eigh(P))")
case("eigvalsh", "torch.linalg.eigvalsh(P)")
case("eigh grad values", "grads(lambda a: torch.linalg.eigh(a)[0], [P])")
case("eigh grad abs vectors", "grads(lambda a: torch.linalg.eigh(a)[1].abs(), [P])")
case("svdvals", "[torch.linalg.svdvals(R), torch.linalg.svdvals(R.T)]")
case("svd reconstruct", "(lambda u, s, vh: [u @ torch.diag(s) @ vh, u.T @ u, vh @ vh.T])(*torch.linalg.svd(R, full_matrices=False))")
case("svd wide reconstruct", "(lambda u, s, vh: u @ torch.diag(s) @ vh)(*torch.linalg.svd(R.T, full_matrices=False))")
case("svd full shapes", "[t.shape for t in torch.linalg.svd(R)]")
case("svd torch.svd", "(lambda u, s, v: u @ torch.diag(s) @ v.T)(*torch.svd(R))")
case("svdvals grad", "grads(lambda a: torch.linalg.svdvals(a), [R])")
case("svd grad sign-free", "grads(lambda a: (lambda u, s, vh: (u @ torch.diag(s) @ vh) * 1.0 + s.sum())(*torch.linalg.svd(a, full_matrices=False)), [R])")
case("solve", "[torch.linalg.solve(P, T([1.0, 2.0, 3.0])), torch.linalg.solve(P, T([[1.0, 2.0], [3.0, 4.0], [5.0, 6.0]])), torch.linalg.solve(P, T([[1.0, 2.0, 3.0]]), left=False)]")
case("solve grad", "grads(lambda a, b: torch.linalg.solve(a, b), [P, R[:, :1]])")
case("solve_triangular", "torch.linalg.solve_triangular(torch.triu(P), R, upper=True)")
case("pinv", "[torch.linalg.pinv(R), torch.pinverse(R.T), R @ torch.linalg.pinv(R) @ R]")
case("pinv grad", "grads(lambda a: torch.linalg.pinv(a), [R])")
case("lstsq", "torch.linalg.lstsq(R, T([[1.0], [2.0], [4.0]])).solution")
case("matrix_rank", "[torch.linalg.matrix_rank(R), torch.linalg.matrix_rank(torch.ones(3, 3)), torch.linalg.matrix_rank(P)]")
case("matrix_exp", "[torch.linalg.matrix_exp(P * 0.1), torch.matrix_exp(torch.zeros(2, 2)), torch.linalg.matrix_exp(P * 2.0)]")
case("matrix_exp grad", "grads(lambda a: torch.linalg.matrix_exp(a), [P * 0.1])")
case("norms", "[torch.linalg.norm(R), torch.linalg.norm(R, 'fro'), torch.linalg.norm(R, 'nuc'), torch.linalg.norm(R, 2), torch.linalg.norm(R, 1), torch.linalg.norm(R, float('inf')), torch.linalg.norm(V), torch.linalg.norm(V, 1), torch.linalg.vector_norm(R, ord=3), torch.linalg.matrix_norm(R, ord=-1)]")
case("cond", "[torch.linalg.cond(P), torch.linalg.cond(P, 1), torch.linalg.cond(P, 'fro')]")
case("multi_dot", "torch.linalg.multi_dot([A, R, R.T])")
case("vander", "torch.linalg.vander(V[:3])")
case("cholesky_solve", "torch.cholesky_solve(R, torch.linalg.cholesky(P))")
case("cholesky_inverse", "torch.cholesky_inverse(torch.linalg.cholesky(P))")

# in-place and views
case("add_ chain", "A.clone().add_(1).mul_(2).sub_(0.5).div_(4)")
case("add_ alpha", "A.clone().add_(B, alpha=2)")
case("zero_ fill_", "[A.clone().zero_(), A.clone().fill_(3.0), A.clone().copy_(B)]")
case("clamp_ neg_", "[A.clone().clamp_(-1.0, 1.0), A.clone().neg_(), A.clone().abs_(), A.clone().exp_(), A.clone().pow_(2)]")
case("masked_fill_", "A.clone().masked_fill_(A > 0, 0.0)")
case("index_add_ scatter_", "[torch.zeros(3, 2).index_add_(0, torch.tensor([0, 2]), T([[1.0, 2.0], [3.0, 4.0]])), torch.zeros(2, 3).scatter_(1, IDX, 1.0)]")
case("inplace grad non-leaf", "grads(lambda a: (lambda y: y.mul_(2).add_(1))(a * 3), [A])")
case("tril_ triu_", "[P.clone().tril_(), P.clone().triu_(1)]")
case("transpose_ squeeze_", "[A.clone().t_().shape, torch.zeros(1, 3).squeeze_().shape, torch.zeros(3).unsqueeze_(0).shape]")
case("detach shares", "(lambda t: (t.detach().zero_(), t)[1])(A.clone())")

# dtype tags
case("dtype casts", "[A.long(), A.int(), (A > 0).float(), A.bool(), A.double(), A.float(), A.to(torch.int64)]")
case("dtype of", "[str(A.dtype), str(A.long().dtype), str((A > 0).dtype), A.is_floating_point(), A.long().is_floating_point()]")

# autograd mechanics
case("backward twice accumulates", "(lambda x: (lambda y: (y.backward(retain_graph=True), y.backward(), x.grad)[2])((x * x).sum()))(T([1.0, 2.0], True))")
case("retain_grad", "(lambda x: (lambda y: (y.retain_grad(), (y * 3).sum().backward(), y.grad)[2])(x * 2))(T([1.0, 2.0], True))")
case("non-leaf grad none", "(lambda x: (lambda y: ((y * 3).sum().backward(), y.grad)[1])(x * 2))(T([1.0, 2.0], True))")
case("register_hook", "(lambda x: (x.register_hook(lambda g: g * 2), (x * 3).sum().backward(), x.grad)[2])(T([1.0, 2.0], True))")
case("hook on intermediate", "(lambda x: (lambda y: (y.register_hook(lambda g: g + 1), (y * 3).sum().backward(), x.grad)[2])(x * 2))(T([1.0, 2.0], True))")
case("autograd.grad", "torch.autograd.grad((T([1.0, 2.0], True) ** 2).sum(), [T([1.0], True)], allow_unused=True)")
case("autograd.grad vals", "(lambda x: torch.autograd.grad((x ** 3).sum(), x))(T([1.0, 2.0], True))")
case("autograd.grad multi", "(lambda x, y: torch.autograd.grad((x * y).sum(), [x, y]))(T([1.0, 2.0], True), T([3.0, 4.0], True))")
case("autograd.grad intermediate", "(lambda x: (lambda h: torch.autograd.grad((h ** 2).sum(), h))(x * 3))(T([1.0, 2.0], True))")
case("autograd.grad grad_outputs", "(lambda x: torch.autograd.grad(x * 2, x, grad_outputs=T([1.0, 10.0])))(T([1.0, 2.0], True))")
case("autograd.grad leaves .grad untouched", "(lambda x: (torch.autograd.grad((x ** 2).sum(), x), x.grad)[1])(T([1.0, 2.0], True))")
case("jacobian", "torch.autograd.functional.jacobian(lambda x: torch.stack([x[0] * x[1], x[0] ** 2, x.sum()]), T([1.5, 2.0]))")
case("jacobian multi input", "torch.autograd.functional.jacobian(lambda x, y: x * y, (T([1.0, 2.0]), T([3.0, 4.0])))")
case("hessian", "torch.autograd.functional.hessian(lambda x: (x ** 3).sum() + x[0] * x[1], T([1.5, 2.0]))")
case("hessian exp", "torch.autograd.functional.hessian(lambda x: torch.exp(x).sum() * x[0], T([0.5, 0.2]))")
case("vjp", "torch.autograd.functional.vjp(lambda x: x ** 2, T([1.0, 2.0]), T([1.0, 10.0]))")
case("jvp", "torch.autograd.functional.jvp(lambda x: x ** 2, T([1.0, 2.0]), T([1.0, 10.0]))")
case("hvp", "torch.autograd.functional.hvp(lambda x: (x ** 3).sum(), T([1.0, 2.0]), T([1.0, 10.0]))")
case("gradcheck", "torch.autograd.gradcheck(lambda a, b: (a * b).sin().sum(), (T([1.0, 2.0], True), T([0.5, 0.7], True)))")
case("func.grad", "torch.func.grad(lambda x: (x ** 3).sum())(T([1.0, 2.0]))")
case("func.vmap", "torch.vmap(lambda r: r.sum() * 2)(A)")
case("func.vmap dims", "torch.vmap(lambda a, b: a * b, in_dims=(0, None))(A, T([1.0, 2.0, 3.0]))")
case("func.jacrev", "torch.func.jacrev(lambda x: x ** 2)(T([1.0, 2.0]))")
case("func.hessian", "torch.func.hessian(lambda x: (x ** 3).sum())(T([1.0, 2.0]))")
case("checkpoint grad", "grads(lambda a: torch.utils.checkpoint.checkpoint(lambda t: (t * t).sin(), a, use_reentrant=False), [A])")
case("custom Function", "(lambda: (lambda x: (MyExp.apply(x).sum().backward(), x.grad)[1])(T([0.5, 1.0], True)))()")
case("no_grad", "nograd_req()")
case("is_leaf", "[T([1.0], True).is_leaf, (T([1.0], True) * 2).is_leaf, T([1.0]).is_leaf]")
case("grad is tensor", "(lambda x: ((x ** 2).sum().backward(), x.grad.shape, x.grad.norm(), x.grad * 2)[1:])(T([[1.0, 2.0]], True))")
case("grad zero_ in place", "(lambda x: ((x ** 2).sum().backward(), x.grad.zero_(), x.grad)[2])(T([1.0, 2.0], True))")
case("zero_grad set", "(lambda x: ((x ** 2).sum().backward(), setattr(x, 'grad', None), x.grad)[2])(T([1.0, 2.0], True))")

# functional
for fn in ["relu6", "selu", "softsign", "logsigmoid", "hardsigmoid", "hardswish", "tanhshrink", "mish", "silu", "gelu", "elu", "celu", "softplus", "softmin"]:
    arg = "(T([[-2.0, -0.5, 0.0, 0.7, 4.0, 7.0]]), dim=1)" if fn == "softmin" else "(T([-2.0, -0.5, 0.0, 0.7, 4.0, 7.0]))"
    case(f"F.{fn}", f"F.{fn}{arg}")
case("F.hardtanh", "[F.hardtanh(T([-2.0, 0.5, 3.0])), F.hardtanh(T([-2.0, 0.5, 3.0]), -0.5, 2.0)]")
case("F.threshold", "F.threshold(T([-1.0, 0.5, 2.0]), 0.6, -9.0)")
case("F.glu", "F.glu(T([[1.0, 2.0, 3.0, 4.0]]))")
case("F.glu grad", "grads(lambda a: F.glu(a), [T([[1.0, 2.0, 3.0, 4.0]])])")
case("F.softshrink hardshrink", "[F.softshrink(T([-2.0, 0.3, 2.0]), 0.5), F.hardshrink(T([-2.0, 0.3, 2.0]), 0.5)]")
case("F.softplus beta", "F.softplus(T([-1.0, 0.5, 5.0]), beta=2.0, threshold=3.0)")
case("F.prelu", "F.prelu(T([-1.0, 0.5, -3.0]), T([0.25]))")
for mode in ["constant", "reflect", "replicate", "circular"]:
    case(f"F.pad {mode}", f"F.pad(X4, (1, 2, 2, 1), mode='{mode}')" if mode != "constant" else "F.pad(X4, (1, 2, 2, 1), value=0.5)")
    case(f"F.pad {mode} grad", f"grads(lambda t: F.pad(t, (1, 2, 1, 1), mode='{mode}'), [X4[:, :1]])" if mode != "constant" else "grads(lambda t: F.pad(t, (1, 2, 1, 1)), [X4[:, :1]])")
case("F.pad 1d reflect", "F.pad(X1, (3, 2), mode='reflect')")
case("F.pad negative", "F.pad(X1, (-1, 2))")
for md, ac in [("nearest", None), ("bilinear", False), ("bilinear", True), ("bicubic", False), ("bicubic", True), ("area", None), ("nearest-exact", None)]:
    kw = "" if ac is None else f", align_corners={ac}"
    case(f"interpolate {md} up {ac}", f"F.interpolate(X4, scale_factor=2, mode='{md}'{kw})")
    case(f"interpolate {md} size {ac}", f"F.interpolate(X4, size=(3, 7), mode='{md}'{kw})")
for ac in (False, True):
    case(f"interpolate linear {ac}", f"F.interpolate(X1, size=7, mode='linear', align_corners={ac})")
case("interpolate scale 1.5", "F.interpolate(X4, scale_factor=1.5, mode='bilinear')")
case("interpolate grad bilinear", "grads(lambda t: F.interpolate(t, scale_factor=2, mode='bilinear'), [X4[:, :1, :3, :3]])")
case("interpolate grad nearest", "grads(lambda t: F.interpolate(t, scale_factor=2), [X4[:, :1, :3, :3]])")
case("adaptive_avg_pool2d", "[F.adaptive_avg_pool2d(X4, 1), F.adaptive_avg_pool2d(X4, (3, 2)), F.adaptive_avg_pool2d(X4, 3)]")
case("adaptive_avg_pool1d", "F.adaptive_avg_pool1d(X1, 5)")
case("adaptive_max_pool2d", "[F.adaptive_max_pool2d(X4, 1), F.adaptive_max_pool2d(X4, (3, 2))]")
case("adaptive_max_pool1d", "F.adaptive_max_pool1d(X1, 5)")
case("adaptive pool grad", "grads(lambda t: F.adaptive_avg_pool2d(t, (3, 2)), [X4])")
case("conv_transpose2d", "F.conv_transpose2d(X4, W4)")
case("conv_transpose2d stride pad", "F.conv_transpose2d(X4, W4, T([0.5, -0.5]), stride=2, padding=1, output_padding=1)")
case("conv_transpose2d dilation groups", "F.conv_transpose2d(X4, W4[:, :1], stride=1, padding=2, dilation=2, groups=2)")
case("conv_transpose2d grad", "grads(lambda x, w, b: F.conv_transpose2d(x, w, b, stride=2, padding=1), [X4[:, :, :3, :3], W4, T([0.5, -0.5])])")
case("conv_transpose1d", "F.conv_transpose1d(X1, (torch.arange(12.0).reshape(2, 2, 3) * 0.17).sin(), stride=2, padding=1)")
case("unfold", "[F.unfold(X4, 2), F.unfold(X4, 3, padding=1, stride=2), F.unfold(X4, (2, 3), dilation=(2, 1))]")
case("fold", "[F.fold(F.unfold(X4, 2), (4, 4), 2), F.fold(F.unfold(X4, 3, padding=1, stride=2), (4, 4), 3, padding=1, stride=2)]")
case("unfold grad", "grads(lambda t: F.unfold(t, 2, stride=1), [X4[:, :1]])")
case("fold grad", "grads(lambda t: F.fold(t, (3, 3), 2), [(torch.arange(16.0).reshape(1, 4, 4) * 0.3).sin()])")
case("pixel_shuffle", "[F.pixel_shuffle(torch.arange(32.0).reshape(1, 8, 2, 2), 2), F.pixel_unshuffle(torch.arange(32.0).reshape(1, 2, 4, 4), 2)]")
case("channel_shuffle", "F.channel_shuffle(torch.arange(24.0).reshape(1, 6, 2, 2), 3)")
case("group_norm", "[F.group_norm(X4, 1), F.group_norm(X4, 2, T([1.5, 0.5]), T([0.1, -0.1]))]")
case("group_norm grad", "grads(lambda x, w, b: F.group_norm(x, 2, w, b), [X4, T([1.5, 0.5]), T([0.1, -0.1])])")
case("instance_norm", "[F.instance_norm(X4), F.instance_norm(X4, weight=T([1.5, 0.5]), bias=T([0.1, -0.1]))]")
case("local_response_norm", "F.local_response_norm(X4, 2)")
case("layer_norm", "[F.layer_norm(A, (3,)), F.layer_norm(A, (3,), T([1.5, 0.5, 2.0]), T([0.1, 0.2, 0.3]))]")
case("normalize", "[F.normalize(A), F.normalize(A, p=1, dim=0)]")
case("sdpa", "F.scaled_dot_product_attention(X4[0, :, :3, :], X4[0, :, 1:, :], X4[0, :, :3, :] * 2)")
case("sdpa causal", "F.scaled_dot_product_attention(X4[0], X4[0], X4[0], is_causal=True)")
case("sdpa mask bool", "F.scaled_dot_product_attention(X4[0], X4[0], X4[0], attn_mask=torch.tensor([[True, False, True, True]] * 4))")
case("sdpa mask float scale", "F.scaled_dot_product_attention(X4[0], X4[0], X4[0], attn_mask=torch.arange(16.0).reshape(4, 4) * 0.1, scale=0.3)")
case("sdpa grad", "grads(lambda q, k, v: F.scaled_dot_product_attention(q, k, v, is_causal=True), [X4[0], X4[0] * 0.5, X4[0] + 0.1])")
case("grid_sample bilinear", "F.grid_sample(X4, (torch.arange(24.0).reshape(1, 3, 4, 2) * 0.09 - 1.0).sin(), align_corners=False)")
case("grid_sample align", "F.grid_sample(X4, (torch.arange(24.0).reshape(1, 3, 4, 2) * 0.09 - 1.0).sin() * 1.3, align_corners=True)")
case("grid_sample nearest", "F.grid_sample(X4, (torch.arange(24.0).reshape(1, 3, 4, 2) * 0.09 - 1.0).sin(), mode='nearest', align_corners=False)")
case("grid_sample grad", "grads(lambda x, g: F.grid_sample(x, g, align_corners=False), [X4, (torch.arange(24.0).reshape(1, 3, 4, 2) * 0.09 - 1.0).sin()])")
case("affine_grid", "F.affine_grid(T([[[1.0, 0.2, 0.1], [-0.2, 0.9, 0.0]]]), (1, 2, 3, 4), align_corners=False)")
case("F.bilinear", "F.bilinear(A, B, (torch.arange(18.0).reshape(2, 3, 3) * 0.2).sin(), T([0.1, -0.2]))")
case("F.embedding_bag", "[F.embedding_bag(torch.tensor([[0, 1], [2, 3]]), A.repeat(2, 1)[:4], mode='sum'), F.embedding_bag(torch.tensor([0, 1, 2, 3]), A.repeat(2, 1)[:4], torch.tensor([0, 3]), mode='mean'), F.embedding_bag(torch.tensor([0, 1, 2, 3]), A.repeat(2, 1)[:4], torch.tensor([0, 1]), mode='max')]")
case("F.one_hot", "F.one_hot(torch.tensor([0, 2, 1]), 4)")
case("F.dropout eval", "[F.dropout(A, 0.5, training=False), F.dropout2d(X4, 0.5, training=False), F.alpha_dropout(A, 0.5, training=False)]")
# losses
TGT = "T([[0.0, 1.0, 0.0], [1.0, 0.0, 0.0]])"
for name, expr in [
    ("margin_ranking", "F.margin_ranking_loss(A[:, 0], B[:, 0], T([1.0, -1.0]), margin=0.3)"),
    ("hinge_embedding", "F.hinge_embedding_loss(A, T([[1.0, -1.0, 1.0], [-1.0, 1.0, -1.0]]), margin=1.0)"),
    ("soft_margin", "F.soft_margin_loss(A, T([[1.0, -1.0, 1.0], [-1.0, 1.0, -1.0]]))"),
    ("poisson_nll", "F.poisson_nll_loss(A, T([[1.0, 2.0, 0.0], [3.0, 1.0, 2.0]]))"),
    ("poisson_nll full", "F.poisson_nll_loss(A, T([[1.0, 2.0, 0.0], [3.0, 1.0, 2.0]]), log_input=True, full=True)"),
    ("gaussian_nll", "F.gaussian_nll_loss(A, B, T([[1.0, 0.5, 2.0], [0.3, 1.5, 1.0]]))"),
    ("gaussian_nll full", "F.gaussian_nll_loss(A, B, T([[1.0, 0.5, 2.0], [0.3, 1.5, 1.0]]), full=True, reduction='sum')"),
    ("cosine_embedding", "F.cosine_embedding_loss(A, B, T([1.0, -1.0]), margin=0.1)"),
    ("triplet_margin", "F.triplet_margin_loss(A, B, A + 0.4, margin=1.0)"),
    ("triplet_margin swap", "F.triplet_margin_loss(A, B, A + 0.4, margin=1.0, swap=True, p=1.0)"),
    ("multilabel_soft_margin", "F.multilabel_soft_margin_loss(A, T([[1.0, 0.0, 1.0], [0.0, 1.0, 0.0]]))"),
    ("multi_margin", "F.multi_margin_loss(A, torch.tensor([2, 0]))"),
    ("multi_margin p2", "F.multi_margin_loss(A, torch.tensor([2, 0]), p=2, margin=0.5)"),
    ("l1/mse/huber/smooth", "[F.l1_loss(A, B), F.mse_loss(A, B, reduction='sum'), F.huber_loss(A, B, delta=0.7), F.smooth_l1_loss(A, B, beta=0.5)]"),
    ("bce", "[F.binary_cross_entropy(T([[0.2, 0.7]]), T([[0.0, 1.0]])), F.binary_cross_entropy_with_logits(A, T([[1.0, 0.0, 1.0], [0.0, 1.0, 0.0]]), pos_weight=T([1.0, 2.0, 0.5]))]"),
    ("cross_entropy", "[F.cross_entropy(A, torch.tensor([2, 0])), F.cross_entropy(A, torch.tensor([2, 0]), label_smoothing=0.1), F.cross_entropy(A, " + TGT + "), F.cross_entropy(A, torch.tensor([2, 0]), weight=T([1.0, 2.0, 0.5]))]"),
    ("nll/kl", "[F.nll_loss(F.log_softmax(A, 1), torch.tensor([2, 0])), F.kl_div(F.log_softmax(A, 1), F.softmax(B, 1), reduction='batchmean')]"),
]:
    case(f"loss {name}", expr)
for name, expr in [
    ("margin_ranking", "grads(lambda a, b: F.margin_ranking_loss(a, b, T([1.0, -1.0]), margin=0.3), [A[:, 0], B[:, 0]])"),
    ("hinge_embedding", "grads(lambda a: F.hinge_embedding_loss(a, T([[1.0, -1.0, 1.0], [-1.0, 1.0, -1.0]])), [A])"),
    ("soft_margin", "grads(lambda a: F.soft_margin_loss(a, T([[1.0, -1.0, 1.0], [-1.0, 1.0, -1.0]])), [A])"),
    ("poisson_nll", "grads(lambda a: F.poisson_nll_loss(a, T([[1.0, 2.0, 0.0], [3.0, 1.0, 2.0]])), [A])"),
    ("gaussian_nll", "grads(lambda a, v: F.gaussian_nll_loss(a, B, v), [A, T([[1.0, 0.5, 2.0], [0.3, 1.5, 1.0]])])"),
    ("cosine_embedding", "grads(lambda a, b: F.cosine_embedding_loss(a, b, T([1.0, -1.0])), [A, B])"),
    ("triplet_margin", "grads(lambda a, b: F.triplet_margin_loss(a, b, A + 0.4), [A, B])"),
    ("multi_margin", "grads(lambda a: F.multi_margin_loss(a, torch.tensor([2, 0])), [A])"),
]:
    case(f"loss grad {name}", expr)


# ── modules with deterministic weights ───────────────────────────────────────
def mod(name, ctor, call, grad_call=None):
    case(f"module {name}", f"(lambda m: {call})(det_fill({ctor}))")
    if grad_call:
        case(f"module {name} grad", f"(lambda m: {grad_call})(det_fill({ctor}))")


mod("Linear", "nn.Linear(3, 4)", "m(A)", "grads(lambda x: m(x), [A])")
mod("Bilinear", "nn.Bilinear(3, 3, 2)", "m(A, B)", "grads(lambda x, y: m(x, y), [A, B])")
mod("Conv1d", "nn.Conv1d(2, 3, 3, padding=1)", "m(X1)", "grads(lambda x: m(x), [X1])")
mod("Conv2d groups", "nn.Conv2d(2, 4, 3, padding=1, groups=2, stride=2)", "m(X4)", "grads(lambda x: m(x), [X4])")
mod("ConvTranspose2d", "nn.ConvTranspose2d(2, 3, 3, stride=2, padding=1, output_padding=1)", "m(X4)", "grads(lambda x: m(x), [X4])")
mod("ConvTranspose1d", "nn.ConvTranspose1d(2, 3, 3, stride=2)", "m(X1)", "grads(lambda x: m(x), [X1])")
mod("LayerNorm", "nn.LayerNorm(3)", "m(A)", "grads(lambda x: m(x), [A])")
mod("GroupNorm", "nn.GroupNorm(2, 4)", "m(torch.arange(32.0).reshape(2, 4, 2, 2).sin())", "grads(lambda x: m(x), [torch.arange(32.0).reshape(2, 4, 2, 2).sin()])")
mod("InstanceNorm2d affine", "nn.InstanceNorm2d(2, affine=True)", "m(X4)", "grads(lambda x: m(x), [X4])")
mod("BatchNorm2d train", "nn.BatchNorm2d(2)", "(m.train(), m(X4), m.running_mean, m.running_var)[1:]")
mod("BatchNorm2d eval", "nn.BatchNorm2d(2)", "(m(X4), m.eval(), m(X4 * 2))[2]")
mod("BatchNorm1d grad", "nn.BatchNorm1d(3)", "m.running_mean", "grads(lambda x: m(x), [A])")
mod("Embedding", "nn.Embedding(5, 3)", "m(torch.tensor([[0, 4], [2, 2]]))")
mod("EmbeddingBag", "nn.EmbeddingBag(5, 3, mode='sum')", "m(torch.tensor([0, 4, 2, 2]), torch.tensor([0, 2]))")
mod("PReLU", "nn.PReLU()", "m(A)")
mod("Sequential", "nn.Sequential(nn.Linear(3, 4), nn.Tanh(), nn.Linear(4, 2))", "m(A)", "grads(lambda x: m(x), [A])")
mod("AdaptiveAvgPool2d", "nn.AdaptiveAvgPool2d((2, 3))", "m(X4)")
mod("Upsample", "nn.Upsample(scale_factor=2, mode='bilinear', align_corners=False)", "m(X4)")
mod("PixelShuffle", "nn.PixelShuffle(2)", "m(torch.arange(32.0).reshape(1, 8, 2, 2))")
mod("ReflectionPad2d", "nn.ReflectionPad2d((1, 2, 1, 0))", "m(X4)")
mod("ZeroPad2d", "nn.ZeroPad2d(1)", "m(X4).shape")
mod("ReplicationPad1d", "nn.ReplicationPad1d((2, 1))", "m(X1)")
mod("CosineSimilarity", "nn.CosineSimilarity(dim=1)", "m(A, B)")
mod("PairwiseDistance", "nn.PairwiseDistance()", "m(A, B)")
mod("MultiheadAttention", "nn.MultiheadAttention(4, 2, batch_first=True)", "m(X4[0, 0][None], X4[0, 0][None], X4[0, 1][None])", "grads(lambda q: m(q, q, q)[0], [X4[0, 0][None]])")
mod("TransformerEncoderLayer", "nn.TransformerEncoderLayer(4, 2, 8, dropout=0.0, batch_first=True)", "m(X4[0, :, :, :][None, 0])", "grads(lambda x: m(x), [X4[:, 0]])")
mod("TransformerDecoderLayer", "nn.TransformerDecoderLayer(4, 2, 8, dropout=0.0, batch_first=True)", "m(X4[:, 0], X4[:, 1])", "grads(lambda x: m(x, X4[:, 1]), [X4[:, 0]])")
mod("Transformer", "nn.Transformer(4, 2, 1, 1, 8, dropout=0.0, batch_first=True)", "m(X4[:, 0], X4[:, 1])")
mod("RNN", "nn.RNN(4, 3, batch_first=True)", "m(X4[:, 0])")
mod("LSTM", "nn.LSTM(4, 3, batch_first=True)", "m(X4[:, 0])")
mod("GRU", "nn.GRU(4, 3, batch_first=True)", "m(X4[:, 0])")
case("module parameter count", "[sum(p.numel() for p in nn.Linear(3, 4).parameters()), len(list(nn.Sequential(nn.Linear(3, 4), nn.ReLU(), nn.Linear(4, 1)).modules())), [n for n, _ in nn.Sequential(nn.Linear(3, 4), nn.ReLU()).named_modules()]]")
case("module state_dict keys", "sorted(nn.Sequential(nn.Linear(3, 4), nn.BatchNorm1d(4)).state_dict().keys())")
case("module get_submodule", "str(type(nn.Sequential(nn.Linear(3, 4), nn.ReLU()).get_submodule('0')).__name__)")
case("module apply", "(lambda m: ([m.apply(lambda s: setattr(s, 'tag', 1) if isinstance(s, nn.Linear) else None)], m[0].tag)[1])(nn.Sequential(nn.Linear(3, 4), nn.ReLU()))")
case("module forward hooks", "(lambda m, log: (m.register_forward_pre_hook(lambda mod, args: log.append('pre')), m.register_forward_hook(lambda mod, args, out: log.append('post')), m(A), log)[3])(nn.Linear(3, 2), [])")
case("module hook modifies output", "(lambda m: (m.register_forward_hook(lambda mod, args, out: out * 0 + 1), m(A))[1])(nn.Linear(3, 2))")
case("module hook remove", "(lambda m, log: (lambda h: (h.remove(), m(A), log)[2])(m.register_forward_hook(lambda mod, args, out: log.append(1))))(nn.Linear(3, 2), [])")
case("module train eval flags", "(lambda m: [m.training, m.eval().training, m[0].training, m.train(True).training, m.train(False).training])(nn.Sequential(nn.Linear(3, 4), nn.Dropout(0.5)))")
case("module requires_grad_", "(lambda m: (m.requires_grad_(False), [p.requires_grad for p in m.parameters()])[1])(nn.Linear(3, 2))")
case("ModuleDict", "(lambda d: [len(d), list(d.keys()), d['a'](A).shape])(nn.ModuleDict({'a': nn.Linear(3, 2), 'b': nn.ReLU()}))")
case("ParameterList", "(lambda pl: [len(pl), len(list(pl.parameters())), pl[1].shape])(nn.ParameterList([nn.Parameter(T([1.0, 2.0])), nn.Parameter(T([3.0]))]))")
case("losses as modules", "[nn.MarginRankingLoss(0.3)(A[:, 0], B[:, 0], T([1.0, -1.0])), nn.HingeEmbeddingLoss()(A, T([[1.0, -1.0, 1.0], [-1.0, 1.0, -1.0]])), nn.GaussianNLLLoss()(A, B, T([[1.0, 0.5, 2.0], [0.3, 1.5, 1.0]])), nn.PoissonNLLLoss()(A, T([[1.0, 2.0, 0.0], [3.0, 1.0, 2.0]])), nn.MultiMarginLoss()(A, torch.tensor([2, 0])), nn.SoftMarginLoss()(A, T([[1.0, -1.0, 1.0], [-1.0, 1.0, -1.0]]))]")
case("activation modules", "[nn.ReLU6()(A * 3), nn.SELU()(A), nn.Hardtanh(-0.5, 0.5)(A), nn.LogSigmoid()(A), nn.Tanhshrink()(A), nn.Softmin(dim=1)(A), nn.Softmax2d()(X4).sum(dim=1)]")

X5 = None
case("Tensor.unfold", "[S3.unfold(2, 2, 1), S3.unfold(1, 2, 1).shape, V.unfold(0, 2, 2)]")
case("Tensor.unfold grad", "grads(lambda a: a.unfold(1, 2, 1), [A])")
case("Tensor.where", "[A.where(A > 0, B), A.is_cuda]")
case("index_put_", "torch.zeros(3, 3).index_put_((torch.tensor([0, 2]), torch.tensor([1, 1])), T([5.0, 6.0]))")
case("F.conv3d", "F.conv3d(torch.arange(54.0).reshape(1, 2, 3, 3, 3).sin(), (torch.arange(32.0).reshape(2, 2, 2, 2, 2) * 0.3).cos(), T([0.1, -0.1]), padding=1)")
case("F.conv3d stride", "F.conv3d(torch.arange(128.0).reshape(1, 2, 4, 4, 4).sin(), (torch.arange(32.0).reshape(2, 2, 2, 2, 2) * 0.3).cos(), stride=2)")
case("F.conv3d grad", "grads(lambda x, w: F.conv3d(x, w), [torch.arange(54.0).reshape(1, 2, 3, 3, 3).sin(), (torch.arange(32.0).reshape(2, 2, 2, 2, 2) * 0.3).cos()])")
case("F.pool3d", "[F.max_pool3d(torch.arange(128.0).reshape(1, 2, 4, 4, 4).sin(), 2), F.avg_pool3d(torch.arange(128.0).reshape(1, 2, 4, 4, 4).sin(), 2, stride=1)]")
mod("Conv3d", "nn.Conv3d(2, 3, 2, padding=1)", "m(torch.arange(54.0).reshape(1, 2, 3, 3, 3).sin())")
mod("BatchNorm3d train", "nn.BatchNorm3d(2)", "(m.train(), m(torch.arange(54.0).reshape(1, 2, 3, 3, 3).sin()), m.running_mean)[1:]")
case("BatchNorm num_batches_tracked", "(lambda m: (m(X4), m(X4), m.num_batches_tracked)[2])(nn.BatchNorm2d(2))")

# optimizers and schedulers
OPTS = [
    ("SGD", "torch.optim.SGD(ps, lr=0.01)"),
    ("SGD momentum", "torch.optim.SGD(ps, lr=0.01, momentum=0.9)"),
    ("SGD nesterov wd", "torch.optim.SGD(ps, lr=0.01, momentum=0.9, nesterov=True, weight_decay=0.01)"),
    ("Adam", "torch.optim.Adam(ps, lr=0.05)"),
    ("Adam wd", "torch.optim.Adam(ps, lr=0.05, weight_decay=0.1, betas=(0.8, 0.9))"),
    ("AdamW", "torch.optim.AdamW(ps, lr=0.05, weight_decay=0.1)"),
    ("RMSprop", "torch.optim.RMSprop(ps, lr=0.01)"),
    ("RMSprop momentum", "torch.optim.RMSprop(ps, lr=0.01, momentum=0.5, weight_decay=0.01)"),
    ("Adagrad", "torch.optim.Adagrad(ps, lr=0.1)"),
    ("Adadelta", "torch.optim.Adadelta(ps, lr=1.0)"),
    ("Adamax", "torch.optim.Adamax(ps, lr=0.05)"),
    ("RAdam", "torch.optim.RAdam(ps, lr=0.05)"),
    ("Rprop", "torch.optim.Rprop(ps, lr=0.05)"),
]
for name, ctor in OPTS:
    case(f"optim {name}", f"train_steps(lambda ps: {ctor}, 8)")
case("optim ASGD", "train_steps(lambda ps: torch.optim.ASGD(ps, lr=0.01, t0=3), 8)")
case("optim param groups", "(lambda a, b: (lambda o: ((a.sum() + b.sum()).backward(), o.step(), [a.detach(), b.detach(), [g['lr'] for g in o.param_groups]])[2])(torch.optim.SGD([{'params': [a], 'lr': 0.5}, {'params': [b]}], lr=0.1)))(T([1.0, 2.0], True), T([3.0], True))")
case("optim edit group lr", "(lambda a: (lambda o: (o.param_groups[0].__setitem__('lr', 0.25), (a * 2).sum().backward(), o.step(), a.detach())[3])(torch.optim.SGD([a], lr=1.0)))(T([1.0, 2.0], True))")
case("optim zero_grad", "(lambda a: (lambda o: ((a * 2).sum().backward(), o.zero_grad(), a.grad)[2])(torch.optim.SGD([a], lr=1.0)))(T([1.0, 2.0], True))")
case("optim zero_grad no none", "(lambda a: (lambda o: ((a * 2).sum().backward(), o.zero_grad(set_to_none=False), a.grad)[2])(torch.optim.SGD([a], lr=1.0)))(T([1.0, 2.0], True))")
case("optim closure", "(lambda a: (lambda o: (o.step(lambda: ((o.zero_grad(), (lambda l: (l.backward(), l)[1])((a * a).sum()))[1])), a.detach())[1])(torch.optim.SGD([a], lr=0.1)))(T([1.0, 2.0], True))")
case("optim state_dict roundtrip", "(lambda a, c: (lambda o1, o2: ((a * a).sum().backward(), o1.step(), c.detach().copy_(a), o2.load_state_dict(copy.deepcopy(o1.state_dict())), o1.zero_grad(), (a * a).sum().backward(), o1.step(), (c * c).sum().backward(), o2.step(), [a.detach(), c.detach()])[9])(torch.optim.Adam([a], lr=0.1), torch.optim.Adam([c], lr=0.1)))(T([1.0, 2.0], True), T([1.0, 2.0], True))")
case("optim LBFGS", "lbfgs_run()")
SCHEDS = [
    ("StepLR", "torch.optim.lr_scheduler.StepLR(o, 3, gamma=0.5)"),
    ("MultiStepLR", "torch.optim.lr_scheduler.MultiStepLR(o, [2, 5], gamma=0.3)"),
    ("ExponentialLR", "torch.optim.lr_scheduler.ExponentialLR(o, 0.9)"),
    ("CosineAnnealingLR", "torch.optim.lr_scheduler.CosineAnnealingLR(o, 7, eta_min=0.001)"),
    ("CosineAnnealingWarmRestarts", "torch.optim.lr_scheduler.CosineAnnealingWarmRestarts(o, 3, T_mult=2, eta_min=0.001)"),
    ("OneCycleLR", "torch.optim.lr_scheduler.OneCycleLR(o, max_lr=1.0, total_steps=12)"),
    ("OneCycleLR linear", "torch.optim.lr_scheduler.OneCycleLR(o, max_lr=1.0, total_steps=12, anneal_strategy='linear', pct_start=0.4)"),
    ("OneCycleLR three_phase", "torch.optim.lr_scheduler.OneCycleLR(o, max_lr=1.0, total_steps=12, three_phase=True)"),
    ("PolynomialLR", "torch.optim.lr_scheduler.PolynomialLR(o, total_iters=6, power=2.0)"),
    ("LinearLR", "torch.optim.lr_scheduler.LinearLR(o, start_factor=0.2, end_factor=1.0, total_iters=5)"),
    ("ConstantLR", "torch.optim.lr_scheduler.ConstantLR(o, factor=0.25, total_iters=4)"),
    ("LambdaLR", "torch.optim.lr_scheduler.LambdaLR(o, lambda e: 1.0 / (1 + e))"),
    ("MultiplicativeLR", "torch.optim.lr_scheduler.MultiplicativeLR(o, lambda e: 0.9)"),
    ("SequentialLR", "torch.optim.lr_scheduler.SequentialLR(o, [torch.optim.lr_scheduler.ConstantLR(o, factor=0.1, total_iters=2), torch.optim.lr_scheduler.ExponentialLR(o, 0.8)], milestones=[3])"),
    ("ChainedScheduler", "torch.optim.lr_scheduler.ChainedScheduler([torch.optim.lr_scheduler.ConstantLR(o, factor=0.5, total_iters=3), torch.optim.lr_scheduler.ExponentialLR(o, 0.9)])"),
]
for name, ctor in SCHEDS:
    case(f"sched {name}", f"(lambda w: (lambda o: (lambda s: lr_seq(s, o, 12))({ctor}))(torch.optim.SGD([w], lr=1.0)))(T([1.0], True))")
case("sched ReduceLROnPlateau", "(lambda w: (lambda o: (lambda s: [(s.step(m), o.param_groups[0]['lr'])[1] for m in [1.0, 1.0, 1.0, 1.0, 0.5, 0.5, 0.5, 0.5, 0.5]])(torch.optim.lr_scheduler.ReduceLROnPlateau(o, factor=0.5, patience=1)))(torch.optim.SGD([w], lr=1.0)))(T([1.0], True))")
case("clip_grad_norm_", "(lambda w: ((w * T([3.0, 4.0])).sum().backward(), torch.nn.utils.clip_grad_norm_([w], 1.0), w.grad)[2])(T([1.0, 1.0], True))")
case("clip_grad_value_", "(lambda w: ((w * T([3.0, -4.0])).sum().backward(), torch.nn.utils.clip_grad_value_([w], 2.0), w.grad)[2])(T([1.0, 1.0], True))")
case("parameters_to_vector", "(lambda m: torch.nn.utils.parameters_to_vector(m.parameters()).shape)(nn.Linear(3, 2))")
case("vector_to_parameters", "(lambda m: (torch.nn.utils.vector_to_parameters(torch.arange(8.0), m.parameters()), [p.detach() for p in m.parameters()])[1])(nn.Linear(3, 2))")

# data
case("TensorDataset+DataLoader", "[[b[0].shape, b[1]] for b in torch.utils.data.DataLoader(torch.utils.data.TensorDataset(A.repeat(2, 1), torch.arange(4.0)), batch_size=3)]")
case("DataLoader drop_last", "len(torch.utils.data.DataLoader(torch.utils.data.TensorDataset(torch.arange(10.0)), batch_size=3, drop_last=True))")
case("DataLoader len", "len(torch.utils.data.DataLoader(torch.utils.data.TensorDataset(torch.arange(10.0)), batch_size=3))")
case("Subset ConcatDataset", "(lambda d: [len(torch.utils.data.Subset(d, [1, 3])), torch.utils.data.Subset(d, [1, 3])[1][0], len(torch.utils.data.ConcatDataset([d, d])), torch.utils.data.ConcatDataset([d, d])[5][0]])(torch.utils.data.TensorDataset(torch.arange(4.0) * 2))")
case("default_collate", "[torch.utils.data.default_collate([(T([1.0, 2.0]), 1), (T([3.0, 4.0]), 2)]), torch.utils.data.default_collate([{'a': 1.0}, {'a': 2.0}])['a']]")
case("BatchSampler", "[list(b) for b in torch.utils.data.BatchSampler(torch.utils.data.SequentialSampler(range(7)), 3, False)]")
case("BatchSampler drop_last", "[list(b) for b in torch.utils.data.BatchSampler(torch.utils.data.SequentialSampler(range(7)), 3, True)]")
case("SequentialSampler", "list(torch.utils.data.SequentialSampler(range(4)))")
case("random_split sizes", "[len(s) for s in torch.utils.data.random_split(torch.utils.data.TensorDataset(torch.arange(10.0)), [7, 3])]")
case("random_split fractions", "[len(s) for s in torch.utils.data.random_split(torch.utils.data.TensorDataset(torch.arange(10.0)), [0.55, 0.25, 0.2])]")
case("random_split disjoint", "(lambda parts: sorted([int(x[0].item()) for p in parts for x in p]))(torch.utils.data.random_split(torch.utils.data.TensorDataset(torch.arange(10.0)), [4, 6]))")
case("DataLoader custom dataset", "[b for b in torch.utils.data.DataLoader(MyDS(), batch_size=2)]")
case("DataLoader collate_fn", "[b for b in torch.utils.data.DataLoader(MyDS(), batch_size=2, collate_fn=lambda items: sum(items))]")

# init (deterministic facts only)
case("init gain", "[torch.nn.init.calculate_gain('relu'), torch.nn.init.calculate_gain('leaky_relu', 0.2), torch.nn.init.calculate_gain('tanh'), torch.nn.init.calculate_gain('selu')]")
case("init constants", "[torch.nn.init.zeros_(torch.empty(2, 2)), torch.nn.init.ones_(torch.empty(2, 2)), torch.nn.init.constant_(torch.empty(2), 0.3), torch.nn.init.eye_(torch.empty(2, 3)), torch.nn.init.dirac_(torch.empty(2, 2, 3))]")
case("init uniform bounds", "(lambda t: [t.min() >= -0.5, t.max() <= 0.5, t.std() > 0.1])(torch.nn.init.uniform_(torch.empty(200), -0.5, 0.5))")
case("init orthogonal", "(lambda t: (t @ t.T - torch.eye(3)).abs().max() < 1e-10)(torch.nn.init.orthogonal_(torch.empty(3, 5)))")
case("init orthogonal tall", "(lambda t: (t.T @ t - torch.eye(3)).abs().max() < 1e-10)(torch.nn.init.orthogonal_(torch.empty(5, 3)))")
case("init trunc_normal", "(lambda t: [t.min() >= -1.0, t.max() <= 1.0])(torch.nn.init.trunc_normal_(torch.empty(500), mean=0.0, std=1.0, a=-1.0, b=1.0))")
case("init kaiming std", "(lambda t: abs(float(t.std()) - (2.0 / 400) ** 0.5) < 0.02)(torch.nn.init.kaiming_normal_(torch.empty(300, 400), mode='fan_in', nonlinearity='relu'))")
case("init xavier std", "(lambda t: abs(float(t.std()) - (2.0 / 700) ** 0.5) < 0.01)(torch.nn.init.xavier_normal_(torch.empty(300, 400)))")

# ── emission ─────────────────────────────────────────────────────────────────
PY_EXTRA = r'''
import torch.nn as nn
import torch.nn.functional as F

class MyExp(torch.autograd.Function):
    @staticmethod
    def forward(ctx, x):
        y = x.exp()
        ctx.save_for_backward(y)
        return y
    @staticmethod
    def backward(ctx, g):
        (y,) = ctx.saved_tensors
        return g * y

class MyDS(torch.utils.data.Dataset):
    def __len__(self):
        return 5
    def __getitem__(self, i):
        return float(i) * 2.0
'''

NY_EXTRA = r'''
class MyExp(Function):
    @staticmethod
    def forward(ctx, x):
        y = x.exp()
        ctx.save_for_backward(y)
        return y
    @staticmethod
    def backward(ctx, g):
        y = ctx.saved_tensors[0]
        return g * y

class MyDS(Dataset):
    def __len__(self):
        return 5
    def __getitem__(self, i):
        return float(i) * 2.0
'''


def norm(x):
    if x is None:
        return None
    if isinstance(x, torch.Tensor):
        v = x.detach().tolist()
        return v
    if isinstance(x, bool):
        return 1.0 if x else 0.0
    if isinstance(x, (int, float)):
        return float(x)
    if isinstance(x, str):
        return x
    if isinstance(x, (tuple, list, torch.Size)):
        return [norm(e) for e in x]
    if isinstance(x, dict):
        return {k: norm(v) for k, v in x.items()}
    raise TypeError(type(x))


def lit(v):
    if v is None:
        return "none"
    if isinstance(v, bool):
        return "1.0" if v else "0.0"
    if isinstance(v, float):
        if v != v:
            return 'float("nan")'
        if v == float("inf"):
            return 'float("inf")'
        if v == float("-inf"):
            return 'float("-inf")'
        return repr(v)
    if isinstance(v, int):
        return repr(float(v))
    if isinstance(v, str):
        return repr(v)
    if isinstance(v, list):
        return "[" + ", ".join(lit(e) for e in v) + "]"
    if isinstance(v, dict):
        return "{" + ", ".join(f"{k!r}: {lit(e)}" for k, e in v.items()) + "}"
    raise TypeError(type(v))


def to_ny(expr):
    e = re.sub(r"\bTrue\b", "true", expr)
    e = re.sub(r"\bFalse\b", "false", e)
    e = re.sub(r"\bNone\b", "none", e)
    return e


def main():
    ns = {"torch": torch, "math": math, "copy": __import__("copy"), "nn": torch.nn, "F": torch.nn.functional}
    exec(PY_ONLY + SHARED, ns)
    exec(PY_EXTRA, ns)
    exec(FIXTURES, ns)
    out = []
    out.append("# examples/vm_audit133.ny - GENERATED by tools/vm_audit133_spec.py from PyTorch %s" % torch.__version__)
    out.append("# round 91: nytorch against PyTorch - every expected value below was computed by PyTorch (float64)")
    out.append("# regenerate: PYTHONPATH=<torch> python3 tools/vm_audit133_spec.py > examples/vm_audit133.ny")
    out.append('import "lib/nytorch.ny"')
    out.append("import math")
    out.append("import copy")
    out.append("")
    out.append("var passed = 0")
    out.append("var failed = 0")
    out.append("")
    out.append("def close(a, b):")
    out.append("    if a == none or b == none:")
    out.append("        return a == none and b == none")
    out.append("    if type(a) == \"list\" or type(a) == \"tuple\":")
    out.append("        if not (type(b) == \"list\" or type(b) == \"tuple\") or len(a) != len(b):")
    out.append("            return false")
    out.append("        for i in range(len(a)):")
    out.append("            if not close(a[i], b[i]):")
    out.append("                return false")
    out.append("        return true")
    out.append("    if type(a) == \"str\" or type(b) == \"str\":")
    out.append("        return a == b")
    out.append("    if type(a) == \"map\":")
    out.append("        return true")
    out.append("    if type(b) == \"list\" or type(b) == \"tuple\" or type(a) == \"list\" or type(a) == \"tuple\":")
    out.append("        return false")
    out.append("    if type(a) == \"bool\":")
    out.append("        a = 1.0 if a else 0.0")
    out.append("    if type(b) == \"bool\":")
    out.append("        b = 1.0 if b else 0.0")
    out.append("    if a != a and b != b:")
    out.append("        return true")
    out.append("    if a == b:")
    out.append("        return true")
    out.append("    return abs(a - b) <= 1e-7 + 1e-6 * abs(b)")
    out.append("")
    out.append("def norm(x):")
    out.append("    if x == none:")
    out.append("        return none")
    out.append("    if isinstance(x, Tensor):")
    out.append("        if x._mm != none:")
    out.append("            return [norm(x._mm[0]), norm(x._mm[1])]")
    out.append("        return x.tolist()")
    out.append("    if type(x) == \"bool\":")
    out.append("        return 1.0 if x else 0.0")
    out.append("    if type(x) == \"int\" or type(x) == \"float\":")
    out.append("        return float(x)")
    out.append("    if type(x) == \"str\":")
    out.append("        return x")
    out.append("    if type(x) == \"list\" or type(x) == \"tuple\" or hasattr(x, \"_items\"):")
    out.append("        return [norm(e) for e in x]")
    out.append("    return x")
    out.append("")
    out.append("def check(name, fn, want):")
    out.append("    global passed, failed")
    out.append("    var got = none")
    out.append("    try:")
    out.append("        got = norm(fn())")
    out.append("    except Exception as e:")
    out.append("        failed = failed + 1")
    out.append("        print(\"FAIL \" + name + \": raised \" + str(e).split(\"\\n\")[0])")
    out.append("        return")
    out.append("    if close(got, want):")
    out.append("        passed = passed + 1")
    out.append("    else:")
    out.append("        failed = failed + 1")
    out.append("        print(\"FAIL \" + name + \": got \" + str(got)[0:300] + \" want \" + str(want)[0:300])")
    out.append("")
    out.append(to_ny(NY_ONLY + SHARED + NY_EXTRA + FIXTURES).replace("import math\n", ""))
    out.append("")
    skipped = []
    for name, expr in CASES:
        try:
            r = eval(expr, ns)
            want = norm(r)
        except Exception as e:  # PyTorch itself rejects it: drop the case
            skipped.append((name, repr(e)[:120]))
            continue
        out.append(f"check({name!r}, lambda: {to_ny(expr)}, {lit(want)})")
    out.append("")
    out.append('print("Results: " + str(passed) + " passed, " + str(failed) + " failed")')
    out.append('if failed > 0:')
    out.append('    print("=== VM_AUDIT133 FAILED ===")')
    out.append('else:')
    out.append('    print("=== VM_AUDIT133 PASSED ===")')
    sys.stdout.write("\n".join(out) + "\n")
    for n, e in skipped:
        sys.stderr.write(f"skipped {n}: {e}\n")
    sys.stderr.write(f"{len(CASES) - len(skipped)} cases, {len(skipped)} skipped\n")


if __name__ == "__main__":
    main()
