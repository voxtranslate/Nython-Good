# ─── nytorch linalg ──────────────────────────────────────────────────────────
# torch.linalg and the matching torch.* functions.  The factorizations are the
# native `nt_linalg` kernels (LU with partial pivoting, Cholesky, Householder
# QR with LAPACK's sign convention, cyclic-Jacobi eigh, one-sided-Jacobi SVD),
# batched over the leading dimensions; the gradients are the closed forms used
# by PyTorch (Walter & Lehmann 2010 for Cholesky, Townsend 2016 for SVD,
# Seeger et al. 2017 for QR) and are checked against finite differences by
# `torch.autograd.gradcheck` in examples/vm_audit133.ny.

import "lib/nytorch/tensor.ny"
import "lib/nytorch/torch_ops.ny"

def _la_t(pair):
    # a plain (no-grad) tensor from a native (data, shape) pair
    var s = pair[1]
    return Tensor(_t_fix(pair[0], s), false, s)

def _la_mT(t):
    var nd = len(t.shape)
    var order = []
    var i = 0
    while i < nd - 2:
        order.append(i)
        i = i + 1
    order.append(nd - 1)
    order.append(nd - 2)
    return _t_permute(t, order)

def _la_mm(a, b):
    return _t_matmul(a, b)

def _la_eye_like(n):
    var e = nt_eye(n, none)
    return Tensor(e[0], false, e[1])

def _la_check_float(t):
    if len(t.shape) < 2:
        raise RuntimeError("linalg: The input tensor A must have at least 2 dimensions.")

def _la_diag_embed(v):
    return _m_diag_embed(v)

def _la_inv(a):
    var r = nt_linalg("inv", a.data, a.shape)
    var out = _t_new1(r[0][0], a.shape, a)
    if out.requires_grad:
        def _bw(g):
            var it = _la_mT(Tensor(out.data, false, out.shape))
            var gt = Tensor(g, false, out.shape)
            var ga = _la_mm(_la_mm(it, gt), it)
            a._acc(_t_bin("mul", ga, Tensor(-1.0)).data)
        out._bw = _bw
    return out

def _la_det(a):
    var r = nt_linalg("det", a.data, a.shape)
    var so = a.shape[0:len(a.shape) - 2]
    var out = _t_new1(_t_fix(r[0][0], so), so, a)
    if out.requires_grad:
        def _bw(g):
            var it = _la_mT(_la_t(nt_linalg("inv", a.data, a.shape)[0]))
            var gg = Tensor(g, false, so)
            var d = Tensor(out.data, false, so)
            var coef = _m_unsqueeze(_m_unsqueeze(_t_bin("mul", gg, d), -1), -1)
            a._acc(_t_bin("mul", it, coef).data)
        out._bw = _bw
    return out

def _la_slogdet(a):
    var r = nt_linalg("slogdet", a.data, a.shape)
    var so = a.shape[0:len(a.shape) - 2]
    var sign = Tensor(_t_fix(r[0][0], so), false, so)
    var lg = _t_new1(_t_fix(r[1][0], so), so, a)
    if lg.requires_grad:
        def _bw(g):
            var it = _la_mT(_la_t(nt_linalg("inv", a.data, a.shape)[0]))
            var gg = _m_unsqueeze(_m_unsqueeze(Tensor(g, false, so), -1), -1)
            a._acc(_t_bin("mul", it, gg).data)
        lg._bw = _bw
    var res = _la_named2(sign, lg, "sign", "logabsdet")
    return res

class _NamedTuple2:
    def __init__(self, a, b, na, nb):
        setattr(self, na, a)
        setattr(self, nb, b)
        self._items = [a, b]
    def __iter__(self):
        return iter(self._items)
    def __getitem__(self, i):
        return self._items[i]
    def __len__(self):
        return len(self._items)

class _NamedTuple3:
    def __init__(self, a, b, c, na, nb, nc):
        setattr(self, na, a)
        setattr(self, nb, b)
        setattr(self, nc, c)
        self._items = [a, b, c]
    def __iter__(self):
        return iter(self._items)
    def __getitem__(self, i):
        return self._items[i]
    def __len__(self):
        return len(self._items)

def _la_named2(a, b, na, nb):
    return _NamedTuple2(a, b, na, nb)

def _la_logdet(a):
    var sl = _la_slogdet(a)
    # log of a negative determinant is nan, as in torch.logdet
    var neg = _t_bin("lt", sl[0].detach(), Tensor(0.0))
    var zero = _t_bin("eq", sl[0].detach(), Tensor(0.0))
    var r = sl[1]
    r = _t_where(neg, Tensor(float("nan")), r)
    return _t_where(zero, Tensor(float("-inf")), r)

def _la_cholesky(a, upper=false):
    var r = nt_linalg("cholesky", a.data, a.shape)
    var out = _t_new1(r[0][0], a.shape, a)
    if out.requires_grad:
        def _bw(g):
            var L = Tensor(out.data, false, out.shape)
            var gL = _m_tril(Tensor(g, false, out.shape))
            var phi = _m_tril(_la_mm(_la_mT(L), gL))
            # halve the diagonal
            var half = _t_bin("mul", _m_diag_embed(_m_diagonal(phi, 0, -2, -1)), Tensor(0.5))
            phi = _t_bin("sub", phi, half)
            var Li = _la_t(nt_linalg("inv", L.data, L.shape)[0])
            var gA = _la_mm(_la_mm(_la_mT(Li), phi), Li)
            gA = _t_bin("mul", _t_bin("add", gA, _la_mT(gA)), Tensor(0.5))
            a._acc(gA.data)
        out._bw = _bw
    if upper:
        return _la_mT(out)
    return out

def _la_qr(a, mode="reduced"):
    var r = nt_linalg("qr", a.data, a.shape, none, none, mode)
    var qs = r[0][1]
    var rs = r[1][1]
    var Qd = Tensor(_t_fix(r[0][0], qs), false, qs)
    var Rd = Tensor(_t_fix(r[1][0], rs), false, rs)
    if mode == "r":
        Qd = Tensor(tensor([]), false, [0])
    if not (a.requires_grad and _grad_state[0]):
        return _la_named2(Qd, Rd, "Q", "R")
    # one node carrying both outputs: Q and R share a joint backward
    var joint = _t_newn(r[0][0], qs, [a])
    var rnode = _t_newn(r[1][0], rs, [a])
    def _bw_q(g):
        _la_qr_bw(a, Qd, Rd, Tensor(g, false, qs), none)
    def _bw_r(g):
        _la_qr_bw(a, Qd, Rd, none, Tensor(g, false, rs))
    joint._bw = _bw_q
    rnode._bw = _bw_r
    return _la_named2(joint, rnode, "Q", "R")

def _la_qr_bw(a, Q, R, gQ, gR):
    var m = a.shape[len(a.shape) - 2]
    var n = a.shape[len(a.shape) - 1]
    if m < n:
        raise NotImplementedError("qr backward for wide matrices (m < n) is not implemented")
    var z = _o_zeros(Q.shape)
    var zr = _o_zeros(R.shape)
    var gq = gQ
    if gq == none:
        gq = z
    var gr = gR
    if gr == none:
        gr = zr
    # M = R gR^T - gQ^T Q;  b = gQ + Q copyltu(M);  gA = b R^{-T}
    var M = _t_bin("sub", _la_mm(R, _la_mT(gr)), _la_mm(_la_mT(gq), Q))
    var low = _m_tril(M, -1)
    var sym = _t_bin("add", _t_bin("add", low, _la_mT(low)), _m_diag_embed(_m_diagonal(M, 0, -2, -1)))
    var b = _t_bin("add", gq, _la_mm(Q, sym))
    var Ri = _la_t(nt_linalg("inv", R.data, R.shape)[0])
    a._acc(_la_mm(b, _la_mT(Ri)).data)

def _la_eigh(a, UPLO="L"):
    var r = nt_linalg("eigh", a.data, a.shape)
    var ws = r[0][1]
    var vs = r[1][1]
    var W = _t_newn(r[0][0], ws, [a])
    var V = _t_newn(r[1][0], vs, [a])
    if W.requires_grad:
        var Wd = Tensor(_t_fix(r[0][0], ws), false, ws)
        var Vd = Tensor(_t_fix(r[1][0], vs), false, vs)
        def _bw_w(g):
            # gA = V diag(gW) V^T
            var gw = Tensor(g, false, ws)
            a._acc(_la_mm(_t_bin("mul", Vd, _m_unsqueeze(gw, -2)), _la_mT(Vd)).data)
        def _bw_v(g):
            var gv = Tensor(g, false, vs)
            var E = _t_bin("sub", _m_unsqueeze(Wd, -2), _m_unsqueeze(Wd, -1))
            var n = vs[len(vs) - 1]
            var eye = _la_eye_like(n)
            var Einv = _t_where(_t_bin("eq", E, Tensor(0.0)), Tensor(0.0), _t_bin("div", Tensor(1.0), _t_bin("add", E, eye)))
            var VhgV = _la_mm(_la_mT(Vd), gv)
            VhgV = _t_bin("mul", _t_bin("sub", VhgV, _la_mT(VhgV)), Tensor(0.5))
            var mid = _t_bin("mul", VhgV, Einv)
            a._acc(_la_mm(_la_mm(Vd, mid), _la_mT(Vd)).data)
        W._bw = _bw_w
        V._bw = _bw_v
    return _la_named2(W, V, "eigenvalues", "eigenvectors")

def _la_eigvalsh(a, UPLO="L"):
    return _la_eigh(a)[0]

def _la_svd(a, full_matrices=true):
    var r = nt_linalg("svd", a.data, a.shape)
    var us = r[0][1]
    var ss = r[1][1]
    var vs = r[2][1]
    var m = a.shape[len(a.shape) - 2]
    var n = a.shape[len(a.shape) - 1]
    var Ud = Tensor(_t_fix(r[0][0], us), false, us)
    var Sd = Tensor(_t_fix(r[1][0], ss), false, ss)
    var Vhd = Tensor(_t_fix(r[2][0], vs), false, vs)
    var U = _t_newn(r[0][0], us, [a])
    var S = _t_newn(r[1][0], ss, [a])
    var Vh = _t_newn(r[2][0], vs, [a])
    if S.requires_grad:
        def _bw_s(g):
            var gs = Tensor(g, false, ss)
            a._acc(_la_mm(_t_bin("mul", Ud, _m_unsqueeze(gs, -2)), Vhd).data)
        def _bw_u(g):
            _la_svd_bw(a, Ud, Sd, Vhd, Tensor(g, false, us), none)
        def _bw_vh(g):
            _la_svd_bw(a, Ud, Sd, Vhd, none, Tensor(g, false, vs))
        S._bw = _bw_s
        U._bw = _bw_u
        Vh._bw = _bw_vh
    if full_matrices and m != n:
        # complete the orthonormal basis (no gradient through the extra columns)
        var qr_in = Ud if m > n else _la_mT(Vhd)
        var cm = m if m > n else n
        var full = nt_linalg("qr", qr_in.data, qr_in.shape, none, none, "complete")
        var Qf = _la_t(full[0])
        var k = ss[len(ss) - 1]
        if m > n:
            U = _t_cat([U, _t_slice(Qf, len(Qf.shape) - 1, k, cm, 1)], len(Qf.shape) - 1)
        else:
            var extra = _la_mT(_t_slice(Qf, len(Qf.shape) - 1, k, cm, 1))
            Vh = _t_cat([Vh, extra], len(Vh.shape) - 2)
    return _NamedTuple3(U, S, Vh, "U", "S", "Vh")

def _la_svd_bw(a, U, S, Vh, gU, gVh):
    var m = a.shape[len(a.shape) - 2]
    var n = a.shape[len(a.shape) - 1]
    var k = S.shape[len(S.shape) - 1]
    var V = _la_mT(Vh)
    var gu = gU
    if gu == none:
        gu = _o_zeros(U.shape)
    var gv = _o_zeros(V.shape)
    if gVh != none:
        gv = _la_mT(gVh)
    var S2 = _t_un("square", S)
    var E = _t_bin("sub", _m_unsqueeze(S2, -2), _m_unsqueeze(S2, -1))
    var eye = _la_eye_like(k)
    var Einv = _t_where(_t_bin("eq", E, Tensor(0.0)), Tensor(0.0), _t_bin("div", Tensor(1.0), _t_bin("add", E, eye)))
    var UhgU = _la_mm(_la_mT(U), gu)
    var VhgV = _la_mm(_la_mT(V), gv)
    var skU = _t_bin("mul", _t_bin("sub", UhgU, _la_mT(UhgU)), Einv)
    var skV = _t_bin("mul", _t_bin("sub", VhgV, _la_mT(VhgV)), Einv)
    var Sm = _m_unsqueeze(S, -2)
    var Sc = _m_unsqueeze(S, -1)
    var mid = _t_bin("add", _t_bin("mul", skU, Sm), _t_bin("mul", Sc, skV))
    var gA = _la_mm(_la_mm(U, mid), Vh)
    var Sinv = _t_bin("div", Tensor(1.0), S)
    if m > k:
        var proj = _t_bin("sub", gu, _la_mm(U, UhgU))
        gA = _t_bin("add", gA, _la_mm(_t_bin("mul", proj, _m_unsqueeze(Sinv, -2)), Vh))
    if n > k:
        var proj2 = _t_bin("sub", gv, _la_mm(V, VhgV))
        gA = _t_bin("add", gA, _la_mm(U, _t_bin("mul", _m_unsqueeze(Sinv, -1), _la_mT(proj2))))
    a._acc(gA.data)

def _la_svdvals(a):
    return _la_svd(a, false)[1]

def _la_solve(a, b, left=true):
    var B = b
    var vec = false
    if len(b.shape) == len(a.shape) - 1 and b.shape == a.shape[0:len(a.shape) - 1]:
        B = _m_unsqueeze(b, -1)
        vec = true
    if not left:
        return _la_mT(_la_solve(_la_mT(a), _la_mT(B), true))
    # broadcast batch dims
    var bs = _o_bshape([a.shape[0:len(a.shape) - 2], B.shape[0:len(B.shape) - 2]])
    var A2 = a
    var B2 = B
    if a.shape[0:len(a.shape) - 2] != bs:
        A2 = _t_expand(a, bs + a.shape[len(a.shape) - 2:])
    if B.shape[0:len(B.shape) - 2] != bs:
        B2 = _t_expand(B, bs + B.shape[len(B.shape) - 2:])
    var r = nt_linalg("solve", A2.data, A2.shape, B2.data, B2.shape)
    var X = _t_new2(r[0][0], B2.shape, A2, B2)
    if X.requires_grad:
        def _bw(g):
            var Xd = Tensor(X.data, false, X.shape)
            var gt = Tensor(g, false, X.shape)
            var gB = _la_t(nt_linalg("solve", _la_mT(A2).data, _la_mT(A2).shape, gt.data, gt.shape)[0])
            if B2.requires_grad:
                B2._acc(gB.data)
            if A2.requires_grad:
                A2._acc(_t_bin("mul", _la_mm(gB, _la_mT(Xd)), Tensor(-1.0)).data)
        X._bw = _bw
    if vec:
        return _m_squeeze(X, -1)
    return X

def _la_solve_triangular(a, b, upper, left=true, unitriangular=false):
    var A = a
    if upper:
        A = _m_triu(a)
    else:
        A = _m_tril(a)
    if unitriangular:
        var n = a.shape[len(a.shape) - 1]
        var eye = _la_eye_like(n)
        A = _t_bin("add", _t_bin("mul", A, _t_bin("sub", Tensor(1.0), eye)), eye)
    return _la_solve(A, b, left)

def _la_pinv(a, rcond=none, hermitian=false, rtol=none, atol=none):
    var usv = _la_svd(a, false)
    var U = usv[0]
    var S = usv[1]
    var Vh = usv[2]
    var tol = rtol
    if tol == none:
        tol = rcond
    if tol == none:
        var mn = a.shape[len(a.shape) - 1]
        if a.shape[len(a.shape) - 2] > mn:
            mn = a.shape[len(a.shape) - 2]
        tol = 2.220446049250313e-16 * mn
    var smax = _t_reduce("max", S.detach(), -1, true, 1.0)
    var cut = _t_bin("mul", smax, Tensor(float(tol)))
    var keep = _t_bin("gt", S.detach(), cut)
    var Sinv = _t_where(keep, _t_bin("div", Tensor(1.0), _t_where(keep, S, Tensor(1.0))), Tensor(0.0))
    return _la_mm(_t_bin("mul", _la_mT(Vh), _m_unsqueeze(Sinv, -2)), _la_mT(U))

def _la_lstsq(a, b, rcond=none):
    var x = _la_mm(_la_pinv(a), b)
    var res = _t_un("square", _t_bin("sub", _la_mm(a, x), b))
    return _NamedTuple2(x, res, "solution", "residuals")

def _la_matrix_rank(a, tol=none, hermitian=false, atol=none, rtol=none):
    var S = _la_svdvals(a.detach())
    var smax = _t_reduce("max", S, -1, true, 1.0)
    var t = tol
    if t == none:
        var mn = a.shape[len(a.shape) - 1]
        if a.shape[len(a.shape) - 2] > mn:
            mn = a.shape[len(a.shape) - 2]
        t = 2.220446049250313e-16 * mn
        return _o_int(_t_reduce("sum", _t_bin("gt", S, _t_bin("mul", smax, Tensor(float(t)))), -1, false, 1.0))
    return _o_int(_t_reduce("sum", _t_bin("gt", S, Tensor(float(t))), -1, false, 1.0))

def _la_matrix_exp(a):
    # scaling and squaring with a degree-18 Taylor polynomial; differentiable
    # because it is built from matmul / add
    var nrm = _t_reduce("max", _t_reduce("sum", _t_un("abs", a.detach()), -2, false, 1.0), none, false, 1.0).item()
    var s = 0
    while nrm > 0.5:
        nrm = nrm / 2.0
        s = s + 1
    var A = _t_bin("mul", a, Tensor(1.0 / (2.0 ** s)))
    var n = a.shape[len(a.shape) - 1]
    var eye = _la_eye_like(n)
    var term = eye
    var acc = eye
    var k = 1
    while k <= 18:
        term = _t_bin("mul", _la_mm(term, A), Tensor(1.0 / k))
        acc = _t_bin("add", acc, term)
        k = k + 1
    var i = 0
    while i < s:
        acc = _la_mm(acc, acc)
        i = i + 1
    return acc

def _la_vector_norm(x, ord=2, dim=none, keepdim=false):
    var o = ord
    if o == float("inf"):
        return _t_reduce("max", _t_un("abs", x), dim, keepdim, 1.0)
    if o == float("-inf"):
        return _t_reduce("min", _t_un("abs", x), dim, keepdim, 1.0)
    if o == 0:
        return _t_reduce("sum", _t_bin("ne", x.detach(), Tensor(0.0)), dim, keepdim, 1.0)
    if o == 1:
        return _t_reduce("sum", _t_un("abs", x), dim, keepdim, 1.0)
    if o == 2:
        return _t_un("sqrt", _t_reduce("sum", _t_un("square", x), dim, keepdim, 1.0))
    return _t_bin("pow", _t_reduce("sum", _t_bin("pow", _t_un("abs", x), Tensor(float(o))), dim, keepdim, 1.0), Tensor(1.0 / float(o)))

def _la_drop_dims(t, d0, d1, keepdim):
    if keepdim:
        return t
    var nd = len(t.shape)
    var a = _o_dim(d0, nd)
    var b = _o_dim(d1, nd)
    var keep = []
    var i = 0
    while i < nd:
        if i != a and i != b:
            keep.append(t.shape[i])
        i = i + 1
    return _t_reshape(t, keep)

def _la_matrix_norm(x, ord="fro", dim=[-2, -1], keepdim=false):
    var d0 = dim[0]
    var d1 = dim[1]
    if ord == "fro":
        return _la_vector_norm(x, 2, [d0, d1], keepdim)
    if ord == "nuc":
        var sv = _la_svdvals(x)
        return _t_reduce("sum", sv, -1, false, 1.0)
    if ord == 2 or ord == -2:
        var sv2 = _la_svdvals(x)
        if ord == 2:
            return _t_reduce("max", sv2, -1, false, 1.0)
        return _t_reduce("min", sv2, -1, false, 1.0)
    if ord == 1 or ord == -1:
        var cs = _t_reduce("sum", _t_un("abs", x), d0, true, 1.0)
        var red1 = "max"
        if ord == -1:
            red1 = "min"
        return _la_drop_dims(_t_reduce(red1, cs, d1, true, 1.0), d0, d1, keepdim)
    if ord == float("inf") or ord == float("-inf"):
        var rs = _t_reduce("sum", _t_un("abs", x), d1, true, 1.0)
        var red = "max"
        if ord == float("-inf"):
            red = "min"
        return _la_drop_dims(_t_reduce(red, rs, d0, true, 1.0), d0, d1, keepdim)
    raise RuntimeError("linalg.matrix_norm: Order " + str(ord) + " not supported.")

def _la_norm(x, ord=none, dim=none, keepdim=false):
    if ord == none:
        if dim == none:
            return _la_vector_norm(_t_reshape(x, [-1]), 2, none, false) if not keepdim else _t_reshape(_la_vector_norm(_t_reshape(x, [-1]), 2, none, false), [1] * len(x.shape))
        return _la_vector_norm(x, 2, dim, keepdim)
    if dim == none:
        if len(x.shape) == 2:
            return _la_matrix_norm(x, ord, [-2, -1], keepdim)
        return _la_vector_norm(_t_reshape(x, [-1]), ord, none, false)
    if type(dim) == "list" or type(dim) == "tuple":
        if len(dim) == 2:
            return _la_matrix_norm(x, ord, list(dim), keepdim)
        return _la_vector_norm(x, ord, list(dim), keepdim)
    return _la_vector_norm(x, ord, dim, keepdim)

def _la_cond(a, p=none):
    if p == none or p == 2:
        var s = _la_svdvals(a)
        return _t_bin("div", _t_reduce("max", s, -1, false, 1.0), _t_reduce("min", s, -1, false, 1.0))
    if p == -2:
        var s2 = _la_svdvals(a)
        return _t_bin("div", _t_reduce("min", s2, -1, false, 1.0), _t_reduce("max", s2, -1, false, 1.0))
    return _t_bin("mul", _la_matrix_norm(a, p), _la_matrix_norm(_la_inv(a), p))

def _la_multi_dot(tensors):
    var r = tensors[0]
    var i = 1
    while i < len(tensors):
        r = _t_matmul(r, tensors[i])
        i = i + 1
    return r

def _la_vander(x, N=none):
    var n = x.shape[len(x.shape) - 1]
    if N != none:
        n = N
    var cols = []
    var i = 0
    while i < n:
        cols.append(_t_bin("pow", x, Tensor(float(i))))
        i = i + 1
    return _t_stack(cols, -1)

def _la_cross(a, b, dim=-1):
    return _m_cross(a, b, dim)

def _la_diagonal(a, offset=0, dim1=-2, dim2=-1):
    return _m_diagonal(a, offset, dim1, dim2)

def _la_tensorinv(a, ind=2):
    var lead = a.shape[0:ind]
    var tail = a.shape[ind:]
    var n = _o_prod(lead)
    var inv = _la_inv(_t_reshape(a, [n, _o_prod(tail)]))
    return _t_reshape(inv, tail + lead)

def _la_eigvals_sym(a):
    return _la_eigvalsh(a)

def _la_lu_factor(a):
    raise NotImplementedError("torch.linalg.lu_factor is not implemented; use torch.linalg.solve / inv")

class _Linalg:
    def inv(self, a):
        return _la_inv(_t_wrap(a))
    def det(self, a):
        return _la_det(_t_wrap(a))
    def slogdet(self, a):
        return _la_slogdet(_t_wrap(a))
    def cholesky(self, a, upper=false):
        return _la_cholesky(_t_wrap(a), upper)
    def qr(self, a, mode="reduced"):
        return _la_qr(_t_wrap(a), mode)
    def eigh(self, a, UPLO="L"):
        return _la_eigh(_t_wrap(a), UPLO)
    def eigvalsh(self, a, UPLO="L"):
        return _la_eigvalsh(_t_wrap(a), UPLO)
    def svd(self, a, full_matrices=true):
        return _la_svd(_t_wrap(a), full_matrices)
    def svdvals(self, a):
        return _la_svdvals(_t_wrap(a))
    def solve(self, a, b, left=true):
        return _la_solve(_t_wrap(a), _t_wrap(b), left)
    def solve_triangular(self, a, b, upper, left=true, unitriangular=false):
        return _la_solve_triangular(_t_wrap(a), _t_wrap(b), upper, left, unitriangular)
    def pinv(self, a, rcond=none, hermitian=false, rtol=none, atol=none):
        return _la_pinv(_t_wrap(a), rcond, hermitian, rtol, atol)
    def lstsq(self, a, b, rcond=none):
        return _la_lstsq(_t_wrap(a), _t_wrap(b), rcond)
    def matrix_rank(self, a, tol=none, hermitian=false, atol=none, rtol=none):
        return _la_matrix_rank(_t_wrap(a), tol, hermitian, atol, rtol)
    def matrix_power(self, a, n):
        return _m_matrix_power(_t_wrap(a), n)
    def matrix_exp(self, a):
        return _la_matrix_exp(_t_wrap(a))
    def vector_norm(self, x, ord=2, dim=none, keepdim=false):
        return _la_vector_norm(_t_wrap(x), ord, dim, keepdim)
    def matrix_norm(self, x, ord="fro", dim=[-2, -1], keepdim=false):
        return _la_matrix_norm(_t_wrap(x), ord, dim, keepdim)
    def norm(self, x, ord=none, dim=none, keepdim=false):
        return _la_norm(_t_wrap(x), ord, dim, keepdim)
    def cond(self, a, p=none):
        return _la_cond(_t_wrap(a), p)
    def multi_dot(self, tensors):
        return _la_multi_dot([_t_wrap(t) for t in tensors])
    def vander(self, x, N=none):
        return _la_vander(_t_wrap(x), N)
    def cross(self, a, b, dim=-1):
        return _la_cross(_t_wrap(a), _t_wrap(b), dim)
    def diagonal(self, a, offset=0, dim1=-2, dim2=-1):
        return _la_diagonal(_t_wrap(a), offset, dim1, dim2)
    def tensorinv(self, a, ind=2):
        return _la_tensorinv(_t_wrap(a), ind)
    def matmul(self, a, b):
        return _t_matmul(_t_wrap(a), b)
    def inv_ex(self, a):
        return _la_inv(_t_wrap(a))

var linalg = _Linalg()

def _torch_svd(self, a, some=true, compute_uv=true):
    var r = _la_svd(_t_wrap(a), not some)
    return _NamedTuple3(r[0], r[1], _la_mT(r[2]), "U", "S", "V")

def _torch_qr(self, a, some=true):
    return _la_qr(_t_wrap(a), "reduced" if some else "complete")

def _torch_cholesky(self, a, upper=false):
    return _la_cholesky(_t_wrap(a), upper)

def _torch_pinverse(self, a, rcond=0.000000000000001):
    return _la_pinv(_t_wrap(a), rcond)

def _torch_cholesky_solve(self, b, L, upper=false):
    var Lw = _t_wrap(L)
    var A = _la_mm(Lw, _la_mT(Lw)) if not upper else _la_mm(_la_mT(Lw), Lw)
    return _la_solve(A, _t_wrap(b))

def _torch_cholesky_inverse(self, L, upper=false):
    var Lw = _t_wrap(L)
    var A = _la_mm(Lw, _la_mT(Lw)) if not upper else _la_mm(_la_mT(Lw), Lw)
    return _la_inv(A)

def _torch_inverse(self, a):
    return _la_inv(_t_wrap(a))

def _torch_det(self, a):
    return _la_det(_t_wrap(a))

def _torch_logdet(self, a):
    return _la_logdet(_t_wrap(a))

def _torch_slogdet(self, a):
    return _la_slogdet(_t_wrap(a))

def _torch_matrix_exp(self, a):
    return _la_matrix_exp(_t_wrap(a))

def _torch_cdist(self, a, b, p=2.0):
    return _m_cdist(_t_wrap(a), b, p)

def _torch_trapz(self, y, x=none, dx=1.0, dim=-1):
    return _m_trapezoid(_t_wrap(y), x, dx, dim)

def _torch_cumulative_trapezoid(self, y, x=none, dx=1.0, dim=-1):
    return _m_cumulative_trapezoid(_t_wrap(y), x, dx, dim)

def _o_install_linalg():
    _Torch.svd = _torch_svd
    _Torch.qr = _torch_qr
    _Torch.cholesky = _torch_cholesky
    _Torch.pinverse = _torch_pinverse
    _Torch.cholesky_solve = _torch_cholesky_solve
    _Torch.cholesky_inverse = _torch_cholesky_inverse
    _Torch.inverse = _torch_inverse
    _Torch.det = _torch_det
    _Torch.logdet = _torch_logdet
    _Torch.slogdet = _torch_slogdet
    _Torch.matrix_exp = _torch_matrix_exp
    _Torch.trapz = _torch_trapz
    _Torch.trapezoid = _torch_trapz
    _Torch.cumulative_trapezoid = _torch_cumulative_trapezoid
    _Torch.linalg = linalg
    Tensor.inverse = _la_inv
    Tensor.det = _la_det
    Tensor.logdet = _la_logdet
    Tensor.slogdet = _la_slogdet
    Tensor.pinverse = _la_pinv
    Tensor.matrix_exp = _la_matrix_exp
    Tensor.cholesky = _la_cholesky
    Tensor.qr = _la_qr
    Tensor.svd = _torch_svd_method
    Tensor.trapz = _m_trapezoid
    Tensor.trapezoid = _m_trapezoid

def _torch_svd_method(self, some=true, compute_uv=true):
    return _torch_svd(none, self, some, compute_uv)

_o_install_linalg()

def _o_inverse(a):
    return _la_inv(a)
