# ─── nytorch torch_ops ───────────────────────────────────────────────────────
# The rest of torch.* / Tensor.* that tensor.ny does not have: advanced
# indexing, scans, sorting, gather/scatter, shape manipulation, in-place ops,
# special functions, comparisons and logic.  Everything is composed from the
# differentiable primitives of tensor.ny (index_select, slice, cat, where,
# reductions) plus a few native kernels (nt_cumulate, nt_argsort, nt_scatter),
# so autograd comes for free wherever PyTorch has it.
#
# Conventions (kept from tensor.ny): one flat float64 list + shape; a
# "bool" tensor is a 0/1 tensor tagged `_dtype = "bool"`; integer results
# (argmax, sort indices, ...) are tagged "int64".
#
# Module-level functions are attached to Tensor / _Torch below.  They only
# call helpers named `_o_*` / `_t_*` and natives - never a builtin that shares
# a name with a Tensor method (see tensor.ny's LANGUAGE NOTES).

import "lib/nytorch/tensor.ny"

# `slice` is a prelude class: inside a function installed on Tensor a bare
# slice(...) would resolve to the Tensor.slice method, so keep an alias.
var _o_slice = slice
var _o_pyfloat = float
var _o_pyint = int

# ── small helpers ───────────────────────────────────────────────────────────
def _o_dtype(t, name):
    t._dtype = name
    return t

def _o_bool(t):
    t._dtype = "bool"
    return t

def _o_int(t):
    t._dtype = "int64"
    return t

def _o_is_bool(t):
    return isinstance(t, Tensor) and t._dtype == "bool"

def _o_nd(t):
    return len(t.shape)

def _o_prod(xs):
    var n = 1
    var i = 0
    while i < len(xs):
        n = n * xs[i]
        i = i + 1
    return n

def _o_list(x):
    # a list of ints from list / tuple / Tensor / int
    if isinstance(x, Tensor):
        return [int(v) for v in _t_flat(x.data)]
    if type(x) == "list" or type(x) == "tuple":
        return [int(v) for v in x]
    return [int(x)]

def _o_dim(d, nd):
    var n = nd
    if n == 0:
        n = 1
    if d < -n or d >= n:
        raise IndexError("Dimension out of range (expected to be in range of [" + str(-n) + ", " + str(n - 1) + "], but got " + str(d) + ")")
    if d < 0:
        return d + n
    return d

def _o_shape_args(args):
    # f(2, 3) / f([2, 3]) / f((2, 3))
    if len(args) == 1 and (type(args[0]) == "list" or type(args[0]) == "tuple"):
        return [int(v) for v in args[0]]
    return [int(v) for v in args]

def _o_scalar_of(x):
    if isinstance(x, Tensor):
        return x.item()
    return x

def _o_zeros(shape):
    return Tensor(_t_fix(nt_full(shape, 0.0), shape), false, shape)

def _o_full(shape, v):
    return Tensor(_t_fix(nt_full(shape, v), shape), false, shape)

def _o_lit(flat, shape):
    # a tensor from a flat python list of numbers
    var d = tensor(flat)
    return Tensor(_t_fix(d, shape), false, shape)

def _o_arange(n):
    return nt_arange(0, n, 1)

# ── PyTorch-compatible argument forms ───────────────────────────────────────
def _m_reshape(self, *shape):
    return _t_reshape(self, _o_shape_args(shape))

def _m_view(self, *shape):
    return _t_reshape(self, _o_shape_args(shape))

def _m_permute(self, *dims):
    return _t_permute(self, _o_shape_args(dims))

def _m_expand(self, *shape):
    var sh = _o_shape_args(shape)
    var nd = len(sh)
    var off = nd - len(self.shape)
    if off < 0:
        raise RuntimeError("expand: the number of sizes provided (" + str(nd) + ") must be greater or equal to the number of dimensions in the tensor (" + str(len(self.shape)) + ")")
    var i = 0
    var out = []
    while i < nd:
        var s = sh[i]
        if s == -1:
            if i < off:
                raise RuntimeError("expand: -1 is not allowed in a leading, non-existing dimension")
            s = self.shape[i - off]
        out.append(s)
        i = i + 1
    return _t_expand(self, out)

def _m_expand_as(self, other):
    return _t_expand(self, other.shape)

def _m_view_as(self, other):
    return _t_reshape(self, other.shape)

def _m_unflatten(self, dim, sizes):
    var d = _o_dim(dim, _o_nd(self))
    var s = self.shape
    var sz = _o_list(sizes)
    var ns = s[0:d]
    var inf = -1
    var known = 1
    var i = 0
    while i < len(sz):
        if sz[i] == -1:
            inf = i
        else:
            known = known * sz[i]
        i = i + 1
    if inf >= 0:
        sz[inf] = s[d] // known
    return _t_reshape(self, ns + sz + s[d + 1:])

def _m_swapaxes(self, a, b):
    return self.transpose(a, b)

def _m_movedim(self, src, dst):
    var nd = _o_nd(self)
    var sl = _o_list(src)
    var dl = _o_list(dst)
    var i = 0
    while i < len(sl):
        sl[i] = _o_dim(sl[i], nd)
        dl[i] = _o_dim(dl[i], nd)
        i = i + 1
    var order = []
    i = 0
    while i < nd:
        order.append(-1)
        i = i + 1
    i = 0
    while i < len(sl):
        order[dl[i]] = sl[i]
        i = i + 1
    var rest = []
    i = 0
    while i < nd:
        var used = false
        var j = 0
        while j < len(sl):
            if sl[j] == i:
                used = true
            j = j + 1
        if not used:
            rest.append(i)
        i = i + 1
    var k = 0
    i = 0
    while i < nd:
        if order[i] == -1:
            order[i] = rest[k]
            k = k + 1
        i = i + 1
    return _t_permute(self, order)

def _m_mT(self):
    return self.transpose(-2, -1)

def _m_T(self):
    var nd = _o_nd(self)
    if nd < 2:
        return self
    var order = []
    var i = nd - 1
    while i >= 0:
        order.append(i)
        i = i - 1
    return _t_permute(self, order)

def _m_squeeze(self, dim=none):
    if dim == none:
        var ns = []
        var i = 0
        while i < len(self.shape):
            if self.shape[i] != 1:
                ns.append(self.shape[i])
            i = i + 1
        return _t_reshape(self, ns)
    var dl = _o_list(dim)
    var keep = []
    var j = 0
    while j < len(self.shape):
        var drop = false
        var k = 0
        while k < len(dl):
            if _o_dim(dl[k], len(self.shape)) == j and self.shape[j] == 1:
                drop = true
            k = k + 1
        if not drop:
            keep.append(self.shape[j])
        j = j + 1
    return _t_reshape(self, keep)

def _m_unsqueeze(self, dim):
    var nd = len(self.shape) + 1
    var d = dim
    if d < 0:
        d = d + nd
    if d < 0 or d >= nd:
        raise IndexError("Dimension out of range (expected to be in range of [" + str(-nd) + ", " + str(nd - 1) + "], but got " + str(dim) + ")")
    var s = self.shape
    return _t_reshape(self, s[0:d] + [1] + s[d:])

def _m_flatten(self, start_dim=0, end_dim=-1):
    var nd = len(self.shape)
    if nd == 0:
        return _t_reshape(self, [1])
    var a = _o_dim(start_dim, nd)
    var b = _o_dim(end_dim, nd)
    var s = self.shape
    return _t_reshape(self, s[0:a] + [_o_prod(s[a:b + 1])] + s[b + 1:])

def _m_size(self, dim=none):
    if dim == none:
        return self.shape
    return self.shape[_o_dim(dim, len(self.shape))]

def _m_ravel(self):
    return _t_reshape(self, [-1])

def _m_reshape_as(self, other):
    return _t_reshape(self, other.shape)

# ── indexing ────────────────────────────────────────────────────────────────
def _o_norm_slice(sl, n):
    var step = 1
    if sl.step != none:
        step = sl.step
    if step <= 0:
        raise ValueError("step must be greater than zero")
    var a = 0
    if sl.start != none:
        a = sl.start
        if a < 0:
            a = a + n
        if a < 0:
            a = 0
        if a > n:
            a = n
    var b = n
    if sl.stop != none:
        b = sl.stop
        if b < 0:
            b = b + n
        if b < 0:
            b = 0
        if b > n:
            b = n
    if b < a:
        b = a
    return [a, b, step]

def _o_flat_idx(x):
    # a list of ints from an index operand
    if isinstance(x, Tensor):
        return [int(v) for v in _t_flat(x.data)]
    return _o_flat_list(x)

def _o_flat_list(x):
    var out = []
    if type(x) == "list" or type(x) == "tuple":
        var i = 0
        while i < len(x):
            var e = x[i]
            if type(e) == "list" or type(e) == "tuple":
                out = out + _o_flat_list(e)
            else:
                out.append(int(e))
            i = i + 1
        return out
    return [int(x)]

def _o_list_shape(x):
    if type(x) == "list" or type(x) == "tuple":
        if len(x) == 0:
            return [0]
        return [len(x)] + _o_list_shape(x[0])
    return []

def _o_index_tensor(x):
    # (flat ints, shape) of an advanced index
    if isinstance(x, Tensor):
        return [[int(v) for v in _t_flat(x.data)], x.shape]
    return [_o_flat_list(x), _o_list_shape(x)]

def _o_is_mask(x):
    if isinstance(x, Tensor):
        return x._dtype == "bool"
    if type(x) == "list" and len(x) > 0:
        var e = x
        while (type(e) == "list" or type(e) == "tuple") and len(e) > 0:
            e = e[0]
        return type(e) == "bool"
    return false

def _o_mask_tensor(x):
    if isinstance(x, Tensor):
        return x
    var fl = []
    var flat = _o_flat_bool(x)
    var sh = _o_list_shape(x)
    return Tensor(tensor(flat), false, sh)

def _o_flat_bool(x):
    var out = []
    if type(x) == "list" or type(x) == "tuple":
        var i = 0
        while i < len(x):
            out = out + _o_flat_bool(x[i])
            i = i + 1
        return out
    if x:
        return [1.0]
    return [0.0]

def _o_nonzero_flat(t):
    # positions (flat) of the non-zero elements
    var d = _t_flat(t.data)
    var out = []
    var i = 0
    while i < len(d):
        if d[i] != 0:
            out.append(i)
        i = i + 1
    return out

def _o_bshape(shapes):
    var nd = 0
    var i = 0
    while i < len(shapes):
        if len(shapes[i]) > nd:
            nd = len(shapes[i])
        i = i + 1
    var out = []
    var k = 0
    while k < nd:
        var s = 1
        i = 0
        while i < len(shapes):
            var sh = shapes[i]
            var j = k - (nd - len(sh))
            if j >= 0:
                var v = sh[j]
                if v != 1:
                    if s != 1 and s != v:
                        raise RuntimeError("shape mismatch: indexing tensors could not be broadcast together with shapes " + str(shapes))
                    s = v
            i = i + 1
        out.append(s)
        k = k + 1
    return out

# gather the advanced indices adv = [[dim, flat, shape], ...] out of t
def _o_advanced(t, adv):
    var k = len(adv)
    var shapes = []
    var i = 0
    while i < k:
        shapes.append(adv[i][2])
        i = i + 1
    var bs = _o_bshape(shapes)
    var bn = _o_prod(bs)
    var adjacent = true
    i = 1
    while i < k:
        if adv[i][0] != adv[i - 1][0] + 1:
            adjacent = false
        i = i + 1
    var cur = t
    var first = adv[0][0]
    if not adjacent:
        # advanced dims move to the front, as NumPy / PyTorch do
        var order = []
        i = 0
        while i < k:
            order.append(adv[i][0])
            i = i + 1
        var j = 0
        while j < len(cur.shape):
            var used = false
            i = 0
            while i < k:
                if adv[i][0] == j:
                    used = true
                i = i + 1
            if not used:
                order.append(j)
            j = j + 1
        cur = _t_permute(cur, order)
        first = 0
    var sh = cur.shape
    var sizes = sh[first:first + k]
    var tot = _o_prod(sizes)
    # combined linear index
    var comb = []
    var e = 0
    while e < bn:
        comb.append(0)
        e = e + 1
    var stride = tot
    i = 0
    while i < k:
        stride = stride // sizes[i]
        var ex = nt_expand(tensor(adv[i][1]), adv[i][2], bs)
        var n = sizes[i]
        e = 0
        while e < bn:
            var v = int(ex[e])
            if v < -n or v >= n:
                raise IndexError("index " + str(v) + " is out of bounds for dimension " + str(adv[i][0]) + " with size " + str(n))
            if v < 0:
                v = v + n
            comb[e] = comb[e] + v * stride
            e = e + 1
        i = i + 1
    var merged = _t_reshape(cur, sh[0:first] + [tot] + sh[first + k:])
    var r = _t_index_select(merged, first, comb)
    return _t_reshape(r, sh[0:first] + bs + sh[first + k:])

def _o_getitem(a, idx):
    var items = []
    if type(idx) == "tuple":
        items = list(idx)
    else:
        items = [idx]
    # expand the ellipsis
    var consumed = 0
    var ell = -1
    var i = 0
    while i < len(items):
        var it = items[i]
        if it == Ellipsis:
            if ell >= 0:
                raise IndexError("an index can only have a single ellipsis ('...')")
            ell = i
        elif it == none:
            consumed = consumed + 0
        elif _o_is_mask(it):
            consumed = consumed + len(_o_mask_tensor(it).shape)
        else:
            consumed = consumed + 1
        i = i + 1
    var nd = len(a.shape)
    if consumed > nd:
        raise IndexError("too many indices for tensor of dimension " + str(nd))
    if ell >= 0:
        var fill = []
        var f = 0
        while f < nd - consumed:
            fill.append(_o_slice(none, none, none))
            f = f + 1
        items = items[0:ell] + fill + items[ell + 1:]
    var t = a
    var dim = 0
    var adv = []
    i = 0
    while i < len(items):
        var it = items[i]
        var kind = type(it)
        if it == none:
            t = _m_unsqueeze(t, dim)
            dim = dim + 1
        elif kind == "slice":
            var n = t.shape[dim]
            var r = _o_norm_slice(it, n)
            if r[0] != 0 or r[1] != n or r[2] != 1:
                t = _t_slice(t, dim, r[0], r[1], r[2])
            dim = dim + 1
        elif kind == "int" or kind == "bool" and not _o_is_mask(it):
            var n = t.shape[dim]
            var v = it
            if v < -n or v >= n:
                raise IndexError("index " + str(v) + " is out of bounds for dimension " + str(dim) + " with size " + str(n))
            t = _m_squeeze(_t_index_select(t, dim, [v]), dim)
        elif _o_is_mask(it):
            var m = _o_mask_tensor(it)
            var mnd = len(m.shape)
            var tail = t.shape[dim + mnd:]
            var head = t.shape[0:dim]
            var pos = _o_nonzero_flat(m)
            var merged = _t_reshape(t, head + [_o_prod(m.shape)] + tail)
            t = _t_index_select(merged, dim, pos)
            dim = dim + 1
        else:
            var ix = _o_index_tensor(it)
            adv.append([dim, ix[0], ix[1]])
            dim = dim + 1
        i = i + 1
    if len(adv) > 0:
        # the advanced dims are still in place here: indexes of the dims before
        # an int/mask were removed above, so recompute positions as we built them
        t = _o_advanced(t, adv)
    return t

def _m_getitem(self, idx):
    if self._mm != none and (idx == 0 or idx == 1) and type(idx) == "int":
        return self._mm[idx]
    return _o_getitem(self, idx)

# the flat positions in `a` that a[idx] refers to (an index map is indexed the
# same way as the data, then read back)
def _o_positions(a, idx):
    var n = _o_prod(a.shape)
    var pm = Tensor(nt_arange(0, n, 1), false, a.shape)
    return _o_getitem(pm, idx)

def _o_scatter_flat(self, pos_t, value):
    # self[positions] = value, with autograd through value and the rest
    var flat = _t_reshape(self, [-1])
    var shp = pos_t.shape
    var pos = _t_flat(pos_t.data)
    var v = value
    if not isinstance(v, Tensor):
        v = Tensor(float(v))
    var vb = _t_expand(v, shp) if v.shape != shp else v
    var vflat = _t_reshape(vb, [-1])
    var r = _o_scatter_t(flat, 0, Tensor(pos, false, [len(pos)]), vflat, "set")
    return _t_reshape(r, self.shape)

def _m_setitem(self, idx, value):
    if len(self.shape) == 0:
        raise IndexError("cannot index a 0-d tensor")
    var pos_t = _o_positions(self, idx)
    def run(sh):
        return _o_scatter_flat(sh, pos_t, value)
    _o_inplace(self, run)

# ── in-place machinery ──────────────────────────────────────────────────────
# `x.op_()` computes the op out of place from a "shadow" of x (the node x was
# before the call), copies the result into x's storage - views sharing the
# list see it - and makes x the node of the result in the graph.
def _o_shadow(a):
    var dd = a.data
    if type(dd) == "list":
        dd = list(dd)
    var s = Tensor(dd, a.requires_grad, a.shape)
    if a.requires_grad:
        s._prev = a._prev
        s._bw = a._bw
        s._g = none
    s._dtype = a._dtype
    return s

def _o_adopt(a, r):
    if a.requires_grad and a._prev == none and _grad_state[0]:
        raise RuntimeError("a leaf Variable that requires grad is being used in an in-place operation.")
    if r.shape != a.shape:
        if _o_prod(r.shape) == _o_prod(a.shape) and len(r.shape) == 0:
            pass
        else:
            raise RuntimeError("output with shape " + str(a.shape) + " doesn't match the broadcast shape " + str(r.shape))
    if type(a.data) == "list":
        nt_copy_(a.data, _t_flat(r.data))
    else:
        a.data = r.data
    if r.requires_grad:
        a.requires_grad = true
        a._prev = r._prev
        a._bw = r._bw
        a._g = none
    return a

def _o_inplace(a, fn):
    # a: the tensor; fn(shadow) -> result tensor
    var sh = a
    if a.requires_grad and _grad_state[0]:
        sh = _o_shadow(a)
    var r = fn(sh)
    return _o_adopt(a, r)

def _o_mk_inplace(fn):
    def f(self, *args, **kw):
        def run(sh):
            return fn(sh, *args, **kw)
        return _o_inplace(self, run)
    return f

# ── element-wise families ───────────────────────────────────────────────────
def _o_mk_un(op):
    def f(self):
        return _t_un(op, self)
    return f

def _o_mk_tun(op):
    def f(self, t):
        return _t_un(op, _t_wrap(t))
    return f

var _o_unary_ops = ["asin", "acos", "atan", "sinh", "cosh", "asinh", "acosh", "atanh", "log2", "log10", "exp2", "erfc", "erfinv", "lgamma", "digamma", "frac", "sinc", "logit", "relu6", "selu", "tanhshrink", "isinf", "isfinite", "isposinf", "isneginf", "signbit", "tan", "expm1", "trunc", "erf", "isnan", "sin", "cos", "log1p", "rsqrt", "floor", "ceil", "round", "sign", "square", "reciprocal", "exp", "log", "sqrt", "abs", "tanh", "sigmoid", "relu", "neg"]
var _o_bool_ops = {"isinf": true, "isfinite": true, "isposinf": true, "isneginf": true, "signbit": true, "isnan": true}

def _o_install_unary():
    var i = 0
    while i < len(_o_unary_ops):
        var op = _o_unary_ops[i]
        if _o_bool_ops.has_key(op):
            setattr(Tensor, op, _o_mk_bool_un(op))
            setattr(_Torch, op, _o_mk_bool_tun(op))
        else:
            setattr(Tensor, op, _o_mk_un(op))
            setattr(_Torch, op, _o_mk_tun(op))
        setattr(Tensor, op + "_", _o_mk_inplace(_o_mk_tun_plain(op)))
        i = i + 1

def _o_mk_tun_plain(op):
    def f(t):
        return _t_un(op, t)
    return f

def _o_mk_bool_un(op):
    def f(self):
        return _o_bool(_t_un(op, self))
    return f

def _o_mk_bool_tun(op):
    def f(self, t):
        return _o_bool(_t_un(op, _t_wrap(t)))
    return f

def _o_install_binary():
    # (name, native op, swap?)
    var ops = [["atan2", "atan2"], ["arctan2", "atan2"], ["fmod", "fmod"], ["floor_divide", "floordiv"]]
    var i = 0
    while i < len(ops):
        var nm = ops[i][0]
        var op = ops[i][1]
        setattr(Tensor, nm, _o_mk_bin(op))
        setattr(_Torch, nm, _o_mk_tbin(op))
        i = i + 1

def _o_mk_bin(op):
    def f(self, other):
        return _t_bin(op, self, _t_wrap(other))
    return f

def _o_mk_tbin(op):
    def f(self, a, b):
        return _t_bin(op, _t_wrap(a), _t_wrap(b))
    return f

def _m_remainder(self, other):
    # Python's modulo: the sign of the divisor
    var o = _t_wrap(other)
    var q = _t_un("floor", _t_bin("div", self, o))
    return _t_bin("sub", self, _t_bin("mul", q, o))

def _m_hypot(self, other):
    var o = _t_wrap(other)
    return _t_un("sqrt", _t_bin("add", _t_un("square", self), _t_un("square", o)))

def _m_logaddexp(self, other):
    var o = _t_wrap(other)
    var m = _t_bin("max", self, o)
    var md = m.detach()
    return _t_bin("add", md, _t_un("log", _t_bin("add", _t_un("exp", _t_bin("sub", self, md)), _t_un("exp", _t_bin("sub", o, md)))))

def _m_logaddexp2(self, other):
    var o = _t_wrap(other)
    var ln2 = 0.6931471805599453
    return _t_bin("div", _m_logaddexp(_t_bin("mul", self, Tensor(ln2)), _t_bin("mul", o, Tensor(ln2))), Tensor(ln2))

def _m_copysign(self, other):
    var o = _t_wrap(other)
    var neg = _t_un("signbit", o)
    var a = _t_un("abs", self)
    return _t_where(neg, _t_un("neg", a), a)

def _m_xlogy(self, other):
    var o = _t_wrap(other)
    var z = _t_bin("eq", self, Tensor(0.0))
    return _t_where(z, Tensor(0.0), _t_bin("mul", self, _t_un("log", o)))

def _m_lerp(self, end, weight):
    var w = _t_wrap(weight)
    return _t_bin("add", self, _t_bin("mul", w, _t_bin("sub", _t_wrap(end), self)))

def _m_addcmul(self, t1, t2, value=1):
    return _t_bin("add", self, _t_bin("mul", _t_bin("mul", _t_wrap(t1), _t_wrap(t2)), Tensor(float(value))))

def _m_addcdiv(self, t1, t2, value=1):
    return _t_bin("add", self, _t_bin("mul", _t_bin("div", _t_wrap(t1), _t_wrap(t2)), Tensor(float(value))))

def _m_float_power(self, e):
    return _t_bin("pow", self, _t_wrap(e))

def _m_heaviside(self, values):
    var z = _t_bin("eq", self, Tensor(0.0))
    var pos = _t_bin("gt", self, Tensor(0.0))
    return _t_where(z, _t_wrap(values), _t_where(pos, Tensor(1.0), Tensor(0.0)))

def _m_deg2rad(self):
    return _t_bin("mul", self, Tensor(0.017453292519943295))

def _m_rad2deg(self):
    return _t_bin("mul", self, Tensor(57.29577951308232))

def _m_nan_to_num(self, nan=0.0, posinf=none, neginf=none):
    var big = 1.7976931348623157e308
    var pi = big
    if posinf != none:
        pi = posinf
    var ni = 0.0 - big
    if neginf != none:
        ni = neginf
    var r = _t_where(_t_un("isnan", self), Tensor(float(nan)), self)
    r = _t_where(_t_un("isposinf", r), Tensor(float(pi)), r)
    r = _t_where(_t_un("isneginf", r), Tensor(float(ni)), r)
    return r

def _m_sgn(self):
    return _t_un("sign", self)

def _m_positive(self):
    return self

def _m_clamp_min(self, lo):
    return _t_uns("clamp_min", self, float(lo))

def _m_clamp_max(self, hi):
    return _t_uns("clamp_max", self, float(hi))

def _m_clamp2(self, min=none, max=none):
    var r = self
    if isinstance(min, Tensor) or isinstance(max, Tensor):
        if min != none:
            r = _t_bin("max", r, _t_wrap(min))
        if max != none:
            r = _t_bin("min", r, _t_wrap(max))
        return r
    if min != none and max != none:
        return _t_clamp(r, float(min), float(max))
    if min != none:
        return _t_uns("clamp_min", r, float(min))
    if max != none:
        return _t_uns("clamp_max", r, float(max))
    raise RuntimeError("torch.clamp: At least one of 'min' or 'max' must not be None")

# ── comparisons, logic ──────────────────────────────────────────────────────
def _o_bin_bool(op, a, b):
    return _o_bool(_t_bin(op, a, _t_wrap(b)))

def _m_logical_and(self, other):
    var a = _t_bin("ne", self, Tensor(0.0))
    var b = _t_bin("ne", _t_wrap(other), Tensor(0.0))
    return _o_bool(_t_bin("mul", a, b))

def _m_logical_or(self, other):
    var a = _t_bin("ne", self, Tensor(0.0))
    var b = _t_bin("ne", _t_wrap(other), Tensor(0.0))
    return _o_bool(_t_bin("max", a, b))

def _m_logical_not(self):
    return _o_bool(_t_bin("eq", self, Tensor(0.0)))

def _m_logical_xor(self, other):
    var a = _t_bin("ne", self, Tensor(0.0))
    var b = _t_bin("ne", _t_wrap(other), Tensor(0.0))
    return _o_bool(_t_bin("ne", a, b))

def _o_int_binop(self, other, fn):
    var o = _t_wrap(other)
    var r = _t_bin("add", self, _t_bin("mul", o, Tensor(0.0)))
    var shp = r.shape
    var xa = nt_expand(_t_flat(self.data), self.shape, shp)
    var xb = nt_expand(_t_flat(o.data), o.shape, shp)
    var out = []
    var i = 0
    while i < len(xa):
        out.append(float(fn(int(xa[i]), int(xb[i]))))
        i = i + 1
    var t = Tensor(_t_fix(tensor(out), shp), false, shp)
    if self._dtype == "bool" and o._dtype == "bool":
        t._dtype = "bool"
    return t

def _m_bitwise_and(self, other):
    return _o_int_binop(self, other, lambda a, b: a & b)

def _m_bitwise_or(self, other):
    return _o_int_binop(self, other, lambda a, b: a | b)

def _m_bitwise_xor(self, other):
    return _o_int_binop(self, other, lambda a, b: a ^ b)

def _m_bitwise_left_shift(self, other):
    return _o_int_binop(self, other, lambda a, b: a << b)

def _m_bitwise_right_shift(self, other):
    return _o_int_binop(self, other, lambda a, b: a >> b)

def _m_bitwise_not(self):
    if self._dtype == "bool":
        return _m_logical_not(self)
    return _t_bin("sub", Tensor(-1.0), self)

def _m_isclose(self, other, rtol=0.00001, atol=0.00000001, equal_nan=false):
    var o = _t_wrap(other)
    var diff = _t_un("abs", _t_bin("sub", self.detach(), o.detach()))
    var tol = _t_bin("add", Tensor(float(atol)), _t_bin("mul", Tensor(float(rtol)), _t_un("abs", o.detach())))
    var close = _t_bin("le", diff, tol)
    var same = _t_bin("eq", self.detach(), o.detach())
    var r = _m_logical_or(close, same)
    if equal_nan:
        r = _m_logical_or(r, _m_logical_and(_t_un("isnan", self.detach()), _t_un("isnan", o.detach())))
    return _o_bool(r)

def _m_all(self, dim=none, keepdim=false):
    var nz = _o_bool(_t_bin("ne", self.detach(), Tensor(0.0)))
    if dim == none:
        return _o_bool(_t_bin("eq", _t_reduce("min", nz, none, false, 1.0), Tensor(1.0)))
    return _o_bool(_t_bin("eq", _t_reduce("min", nz, dim, keepdim, 1.0), Tensor(1.0)))

def _m_any(self, dim=none, keepdim=false):
    var nz = _t_bin("ne", self.detach(), Tensor(0.0))
    if dim == none:
        return _o_bool(_t_bin("eq", _t_reduce("max", nz, none, false, 1.0), Tensor(1.0)))
    return _o_bool(_t_bin("eq", _t_reduce("max", nz, dim, keepdim, 1.0), Tensor(1.0)))

def _m_count_nonzero(self, dim=none):
    var nz = _t_bin("ne", self.detach(), Tensor(0.0))
    var r = _t_reduce("sum", nz, dim, false, 1.0)
    return _o_int(r)

def _m_nonzero(self, as_tuple=false):
    var d = _t_flat(self.data)
    var sh = self.shape
    var nd = len(sh)
    var rows = []
    var strides = []
    var s = 1
    var i = nd - 1
    while i >= 0:
        strides.append(s)
        s = s * sh[i]
        i = i - 1
    strides.reverse()
    var flat = []
    var count = 0
    i = 0
    while i < len(d):
        if d[i] != 0:
            var rem = i
            var k = 0
            while k < nd:
                flat.append(float(rem // strides[k]))
                rem = rem % strides[k]
                k = k + 1
            count = count + 1
        i = i + 1
    if nd == 0:
        var one = 0
        if _t_flat(self.data)[0] != 0:
            one = 1
        if as_tuple:
            return (_o_int(Tensor(tensor([0.0] * one), false, [one])),)
        return _o_int(Tensor(tensor([]), false, [one, 0]))
    var t = _o_int(Tensor(tensor(flat), false, [count, nd]))
    if as_tuple:
        var parts = []
        var c = 0
        while c < nd:
            parts.append(_o_int(_t_slice(t, 1, c, c + 1, 1).reshape(-1)))
            c = c + 1
        return tuple(parts)
    return t

def _m_masked_fill(self, mask, value):
    var m = mask
    var v = value
    if not isinstance(v, Tensor):
        v = Tensor(float(v))
    return _t_where(_t_bin("ne", _t_wrap(m).detach(), Tensor(0.0)), v, self)

def _m_masked_select(self, mask):
    var m = _t_wrap(mask)
    var shp = _o_bshape([self.shape, m.shape])
    var a = _t_expand(self, shp) if self.shape != shp else self
    var mm = _t_expand(m, shp) if m.shape != shp else m
    var pos = _o_nonzero_flat(mm)
    return _t_index_select(_t_reshape(a, [-1]), 0, pos)

def _m_masked_scatter(self, mask, source):
    var m = _t_wrap(mask)
    var shp = self.shape
    var mm = _t_expand(m, shp) if m.shape != shp else m
    var pos = _o_nonzero_flat(mm)
    var src = _t_reshape(_t_wrap(source), [-1])
    var n = len(pos)
    var take = _t_slice(src, 0, 0, n, 1)
    var r = _o_scatter_t(_t_reshape(self, [-1]), 0, Tensor(tensor([float(p) for p in pos]), false, [n]), take, "set")
    return _t_reshape(r, shp)

def _m_where1(self, cond, other):
    return _t_where(cond, self, other)

# ── gather / scatter ────────────────────────────────────────────────────────
def _o_gather_t(a, dim, index):
    var d = _o_dim(dim, len(a.shape))
    var ix = _t_wrap(index)
    var ixs = ix.shape
    var r = nt_gather(a.data, a.shape, d, ix.data, ixs)
    var out = _t_new1(_t_fix(r, ixs), ixs, a)
    if out.requires_grad:
        var sa = a.shape
        def _bw(g):
            var z = nt_full(sa, 0.0)
            a._acc(_t_fix(nt_scatter(z, sa, d, ix.data, ixs, _t_flat(g), ixs, "add"), sa))
        out._bw = _bw
    return out

def _o_embed_to(g, shape_small, shape_big):
    # zero-pad g (shape_small) up to shape_big at the high end of each dim
    var cur = g
    var cs = shape_small
    var d = 0
    var data = g
    while d < len(shape_big):
        if cs[d] < shape_big[d]:
            data = nt_slice_bw(data, cs[0:d] + [shape_big[d]] + cs[d + 1:], d, 0, cs[d], 1, _o_prod(cs[0:d] + [shape_big[d]] + cs[d + 1:]))
            cs = cs[0:d] + [shape_big[d]] + cs[d + 1:]
        d = d + 1
    return data

def _o_scatter_t(a, dim, index, src, mode):
    var d = _o_dim(dim, len(a.shape))
    var ix = _t_wrap(index)
    var ixs = ix.shape
    var sv = src
    if not isinstance(sv, Tensor):
        sv = Tensor(_t_fix(nt_full(ixs, float(src)), ixs), false, ixs)
    var ss = sv.shape
    var r = nt_scatter(a.data, a.shape, d, ix.data, ixs, sv.data, ss, mode)
    var out = _t_new2(_t_fix(r, a.shape), a.shape, a, sv)
    if out.requires_grad and (mode == "set" or mode == "add"):
        var sa = a.shape
        def _bw(g):
            if a.requires_grad:
                if mode == "add":
                    a._acc(g)
                else:
                    var z = nt_full(ixs, 0.0)
                    a._acc(_t_fix(nt_scatter(g, sa, d, ix.data, ixs, z, ixs, "set"), sa))
            if sv.requires_grad:
                var gg = nt_gather(g, sa, d, ix.data, ixs)
                if ss != ixs:
                    gg = _o_embed_to(gg, ixs, ss)
                sv._acc(_t_fix(gg, ss))
        out._bw = _bw
    return out

def _m_gather(self, dim, index):
    return _o_gather_t(self, dim, index)

def _m_take_along_dim(self, indices, dim=none):
    if dim == none:
        return _o_gather_t(_t_reshape(self, [-1]), 0, _t_reshape(_t_wrap(indices), [-1]))
    var d = _o_dim(dim, len(self.shape))
    var ix = _t_wrap(indices)
    var shp = _o_bshape([self.shape[0:d] + [1] + self.shape[d + 1:], ix.shape[0:d] + [1] + ix.shape[d + 1:]])
    var ish = shp[0:d] + [ix.shape[d]] + shp[d + 1:]
    var ash = shp[0:d] + [self.shape[d]] + shp[d + 1:]
    var a2 = _t_expand(self, ash) if self.shape != ash else self
    var i2 = _t_expand(ix, ish) if ix.shape != ish else ix
    return _o_gather_t(a2, d, i2)

def _m_scatter(self, dim, index, src, reduce=none):
    var mode = "set"
    if reduce == "add":
        mode = "add"
    elif reduce == "multiply":
        mode = "mul"
    return _o_scatter_t(self, dim, index, src, mode)

def _m_scatter_add(self, dim, index, src):
    return _o_scatter_t(self, dim, index, src, "add")

def _m_scatter_reduce(self, dim, index, src, reduce, include_self=true):
    var mode = reduce
    if reduce == "sum":
        mode = "add"
    elif reduce == "prod":
        mode = "mul"
    if include_self:
        return _o_scatter_t(self, dim, index, src, mode)
    # exclude the original values at the touched positions
    var d = _o_dim(dim, len(self.shape))
    var ix = _t_wrap(index)
    var fillv = 0.0
    if mode == "mul":
        fillv = 1.0
    elif mode == "amax":
        fillv = -1.7976931348623157e308
    elif mode == "amin":
        fillv = 1.7976931348623157e308
    var base = _o_scatter_t(self, d, ix, fillv, "set")
    return _o_scatter_t(base, d, ix, src, mode)

def _m_index_add(self, dim, index, source, alpha=1):
    var d = _o_dim(dim, len(self.shape))
    var ix = _t_wrap(index)
    var src = _t_wrap(source)
    if alpha != 1:
        src = _t_bin("mul", src, Tensor(float(alpha)))
    # broadcast the 1-d index along the other dims of source
    var bs = [1] * len(src.shape)
    bs[d] = len(_t_flat(ix.data))
    var full = _t_expand(_t_reshape(ix, bs), src.shape)
    return _o_scatter_t(self, d, full, src, "add")

def _m_index_copy(self, dim, index, source):
    var d = _o_dim(dim, len(self.shape))
    var ix = _t_wrap(index)
    var src = _t_wrap(source)
    var bs = [1] * len(src.shape)
    bs[d] = len(_t_flat(ix.data))
    var full = _t_expand(_t_reshape(ix, bs), src.shape)
    return _o_scatter_t(self, d, full, src, "set")

def _m_index_fill(self, dim, index, value):
    var d = _o_dim(dim, len(self.shape))
    var ix = _o_flat_idx(index)
    var shp = self.shape[0:d] + [len(ix)] + self.shape[d + 1:]
    var bs = [1] * len(self.shape)
    bs[d] = len(ix)
    var idx = _t_expand(Tensor(tensor([float(v) for v in ix]), false, [len(ix)]).reshape(bs), shp)
    return _o_scatter_t(self, d, idx, float(value), "set")

def _m_take(self, index):
    var ix = _t_wrap(index)
    var r = _t_index_select(_t_reshape(self, [-1]), 0, ix)
    return _t_reshape(r, ix.shape)

def _m_put(self, index, source, accumulate=false):
    var ix = _t_reshape(_t_wrap(index), [-1])
    var src = _t_reshape(_t_wrap(source), [-1])
    var mode = "set"
    if accumulate:
        mode = "add"
    return _t_reshape(_o_scatter_t(_t_reshape(self, [-1]), 0, ix, src, mode), self.shape)

def _m_index_put(self, indices, values, accumulate=false):
    var pos = _o_positions(self, tuple(indices))
    var flat = _t_reshape(self, [-1])
    var shp = pos.shape
    var v = _t_wrap(values)
    var vb = _t_expand(v, shp) if v.shape != shp else v
    var mode = "set"
    if accumulate:
        mode = "add"
    var r = _o_scatter_t(flat, 0, _t_reshape(pos, [-1]), _t_reshape(vb, [-1]), mode)
    return _t_reshape(r, self.shape)

# ── cumulative scans ────────────────────────────────────────────────────────
def _o_cum(op, a, dim):
    if len(a.shape) == 0:
        return a
    var d = _o_dim(dim, len(a.shape))
    var sa = a.shape
    var y = _t_fix(nt_cumulate(op, a.data, sa, d), sa)
    var out = _t_new1(y, sa, a)
    if out.requires_grad:
        def _bw(g):
            a._acc(_t_fix(nt_cumulate_bw(op, a.data, sa, d, g), sa))
        out._bw = _bw
    return out

def _m_cumsum(self, dim):
    return _o_cum("sum", self, dim)

def _m_cumprod(self, dim):
    return _o_cum("prod", self, dim)

def _o_named(values, indices):
    # torch.return_types.*: a (values, indices) pair.  The result is a tensor
    # standing for `values` (older code used max(dim) as a plain tensor) that
    # also unpacks as (values, indices), indexes as [0] / [1] and carries
    # .values / .indices.
    var r = Tensor(values.data, values.requires_grad, values.shape)
    if values.requires_grad:
        r._prev = [values]
        def _bw(g):
            values._acc(g)
        r._bw = _bw
    r._dtype = values._dtype
    r.values = values
    r.indices = indices
    r._mm = [values, indices]
    return r

def _o_cumarg(op, a, dim):
    var d = _o_dim(dim, len(a.shape))
    var idx = Tensor(_t_fix(nt_cumarg(op, a.data, a.shape, d), a.shape), false, a.shape)
    _o_int(idx)
    var vals = _o_gather_t(a, d, idx)
    return _o_named(vals, idx)

def _m_cummax(self, dim):
    return _o_cumarg("max", self, dim)

def _m_cummin(self, dim):
    return _o_cumarg("min", self, dim)

def _m_logcumsumexp(self, dim):
    var d = _o_dim(dim, len(self.shape))
    var m = _t_reduce("max", self.detach(), d, true, 1.0)
    var e = _t_un("exp", _t_bin("sub", self, m))
    return _t_bin("add", _t_un("log", _o_cum("sum", e, d)), m)

def _m_diff(self, n=1, dim=-1, prepend=none, append=none):
    var d = _o_dim(dim, len(self.shape))
    var r = self
    if prepend != none:
        r = _t_cat([_t_wrap(prepend), r], d)
    if append != none:
        r = _t_cat([r, _t_wrap(append)], d)
    var k = 0
    while k < n:
        var len_ = r.shape[d]
        r = _t_bin("sub", _t_slice(r, d, 1, len_, 1), _t_slice(r, d, 0, len_ - 1, 1))
        k = k + 1
    return r

# ── sorting ─────────────────────────────────────────────────────────────────
def _o_argsort_t(a, dim, descending):
    if len(a.shape) == 0:
        return _o_int(Tensor(0.0, false, []))
    var d = _o_dim(dim, len(a.shape))
    var ix = nt_argsort(a.data, a.shape, d, descending)
    return _o_int(Tensor(_t_fix(ix, a.shape), false, a.shape))

def _m_argsort(self, dim=-1, descending=false, stable=false):
    return _o_argsort_t(self, dim, descending)

def _m_sort(self, dim=-1, descending=false, stable=false):
    if len(self.shape) == 0:
        return _o_named(self, _o_int(Tensor(0.0, false, [])))
    var idx = _o_argsort_t(self, dim, descending)
    var vals = _o_gather_t(self, dim, idx)
    return _o_named(vals, idx)

def _m_msort(self):
    return _m_sort(self, 0)._mm[0]

def _m_topk(self, k, dim=-1, largest=true, sorted=true):
    var d = _o_dim(dim, len(self.shape))
    var idx = _o_argsort_t(self, d, largest)
    var top = _o_int(_t_slice(idx, d, 0, k, 1))
    var vals = _o_gather_t(self, d, top)
    return _o_named(vals, top)

def _m_kthvalue(self, k, dim=-1, keepdim=false):
    var d = _o_dim(dim, len(self.shape))
    var idx = _o_argsort_t(self, d, false)
    var one = _o_int(_t_slice(idx, d, k - 1, k, 1))
    var vals = _o_gather_t(self, d, one)
    if not keepdim:
        vals = _m_squeeze(vals, d)
        one = _o_int(_m_squeeze(one, d))
    return _o_named(vals, one)

def _m_median(self, dim=none, keepdim=false):
    if dim == none:
        var flat = _t_reshape(self, [-1])
        var n = flat.shape[0]
        var idx = _o_argsort_t(flat, 0, false)
        var mid = _o_int(_t_slice(idx, 0, (n - 1) // 2, (n - 1) // 2 + 1, 1))
        return _m_squeeze(_o_gather_t(flat, 0, mid), 0)
    var d = _o_dim(dim, len(self.shape))
    var n = self.shape[d]
    var idx = _o_argsort_t(self, d, false)
    var one = _o_int(_t_slice(idx, d, (n - 1) // 2, (n - 1) // 2 + 1, 1))
    var vals = _o_gather_t(self, d, one)
    if not keepdim:
        vals = _m_squeeze(vals, d)
        one = _o_int(_m_squeeze(one, d))
    return _o_named(vals, one)

def _m_nanmedian(self, dim=none, keepdim=false):
    return _m_median(self, dim, keepdim)

def _m_mode(self, dim=-1, keepdim=false):
    var d = _o_dim(dim, len(self.shape))
    var moved = _t_permute(self.detach(), _o_move_last(d, len(self.shape)))
    var lanes = moved.shape
    var n = lanes[len(lanes) - 1]
    var flat = _t_flat(moved.data)
    var rows = len(flat) // n
    var vals = []
    var idxs = []
    var r = 0
    while r < rows:
        var seg = flat[r * n:(r + 1) * n]
        var counts = {}
        var best = seg[0]
        var bc = 0
        var i = 0
        while i < n:
            var v = seg[i]
            var c = counts.get(v, 0) + 1
            counts[v] = c
            if c > bc or (c == bc and v < best):
                bc = c
                best = v
            i = i + 1
        var last = 0
        i = 0
        while i < n:
            if seg[i] == best:
                last = i
            i = i + 1
        vals.append(best)
        idxs.append(float(last))
        r = r + 1
    var osh = lanes[0:len(lanes) - 1]
    var vt = Tensor(_t_fix(tensor(vals), osh), false, osh)
    var it = _o_int(Tensor(_t_fix(tensor(idxs), osh), false, osh))
    if keepdim:
        vt = _m_unsqueeze(vt, d)
        it = _o_int(_m_unsqueeze(it, d))
    return _o_named(vt, it)

def _o_move_last(d, nd):
    var order = []
    var i = 0
    while i < nd:
        if i != d:
            order.append(i)
        i = i + 1
    order.append(d)
    return order

def _m_unique(self, sorted=true, return_inverse=false, return_counts=false, dim=none):
    var flat = _t_flat(self.data)
    var n = len(flat)
    var idx = _o_argsort_t(_t_reshape(self.detach(), [-1]), 0, false)
    var order = [int(v) for v in _t_flat(idx.data)]
    var vals = []
    var counts = []
    var inv = [0.0] * n
    var i = 0
    while i < n:
        var v = flat[order[i]]
        if len(vals) == 0 or vals[len(vals) - 1] != v:
            vals.append(v)
            counts.append(0.0)
        counts[len(counts) - 1] = counts[len(counts) - 1] + 1.0
        inv[order[i]] = float(len(vals) - 1)
        i = i + 1
    var u = Tensor(tensor(vals), false, [len(vals)])
    if not return_inverse and not return_counts:
        return u
    var res = [u]
    if return_inverse:
        res.append(_o_int(Tensor(_t_fix(tensor(inv), self.shape), false, self.shape)))
    if return_counts:
        res.append(_o_int(Tensor(tensor(counts), false, [len(counts)])))
    return tuple(res)

def _m_unique_consecutive(self, return_inverse=false, return_counts=false, dim=none):
    var flat = _t_flat(self.data)
    var vals = []
    var counts = []
    var inv = []
    var i = 0
    while i < len(flat):
        if len(vals) == 0 or vals[len(vals) - 1] != flat[i]:
            vals.append(flat[i])
            counts.append(0.0)
        counts[len(counts) - 1] = counts[len(counts) - 1] + 1.0
        inv.append(float(len(vals) - 1))
        i = i + 1
    var u = Tensor(tensor(vals), false, [len(vals)])
    if not return_inverse and not return_counts:
        return u
    var res = [u]
    if return_inverse:
        res.append(_o_int(Tensor(_t_fix(tensor(inv), self.shape), false, self.shape)))
    if return_counts:
        res.append(_o_int(Tensor(tensor(counts), false, [len(counts)])))
    return tuple(res)

def _m_bincount(self, weights=none, minlength=0):
    var flat = _t_flat(self.data)
    var mx = -1
    var i = 0
    while i < len(flat):
        if flat[i] > mx:
            mx = int(flat[i])
        i = i + 1
    var n = mx + 1
    if n < minlength:
        n = minlength
    var out = [0.0] * n
    var w = none
    if weights != none:
        w = _t_flat(_t_wrap(weights).data)
    i = 0
    while i < len(flat):
        var k = int(flat[i])
        if k < 0:
            raise RuntimeError("bincount only supports 1-d non-negative integral inputs.")
        if w == none:
            out[k] = out[k] + 1.0
        else:
            out[k] = out[k] + w[i]
        i = i + 1
    var t = Tensor(tensor(out), false, [n])
    if w == none:
        _o_int(t)
    return t

def _m_histc(self, bins=100, min=0, max=0):
    var flat = _t_flat(self.data)
    var lo = float(min)
    var hi = float(max)
    if lo == 0.0 and hi == 0.0 and len(flat) > 0:
        lo = flat[0]
        hi = flat[0]
        var j = 0
        while j < len(flat):
            if flat[j] < lo:
                lo = flat[j]
            if flat[j] > hi:
                hi = flat[j]
            j = j + 1
    if lo == hi:
        lo = lo - 1.0
        hi = hi + 1.0
    var out = [0.0] * bins
    var i = 0
    while i < len(flat):
        var v = flat[i]
        if v >= lo and v <= hi:
            var b = int((v - lo) / (hi - lo) * bins)
            if b >= bins:
                b = bins - 1
            out[b] = out[b] + 1.0
        i = i + 1
    return Tensor(tensor(out), false, [bins])

def _o_bisect(seq, v, right):
    var lo = 0
    var hi = len(seq)
    while lo < hi:
        var mid = (lo + hi) // 2
        if (right and seq[mid] <= v) or ((not right) and seq[mid] < v):
            lo = mid + 1
        else:
            hi = mid
    return lo

def _m_searchsorted(self, values, right=false, side=none, sorter=none):
    var r = right
    if side == "right":
        r = true
    var v = _t_wrap(values)
    var vf = _t_flat(v.data)
    var out = []
    if len(self.shape) <= 1:
        var seq = _t_flat(self.data)
        var i = 0
        while i < len(vf):
            out.append(float(_o_bisect(seq, vf[i], r)))
            i = i + 1
    else:
        var n = self.shape[len(self.shape) - 1]
        var m = v.shape[len(v.shape) - 1]
        var rows = len(vf) // m
        var sf = _t_flat(self.data)
        var rr = 0
        while rr < rows:
            var seq2 = sf[rr * n:(rr + 1) * n]
            var c = 0
            while c < m:
                out.append(float(_o_bisect(seq2, vf[rr * m + c], r)))
                c = c + 1
            rr = rr + 1
    return _o_int(Tensor(_t_fix(tensor(out), v.shape), false, v.shape))

def _m_bucketize(self, boundaries, right=false):
    return _m_searchsorted(_t_wrap(boundaries), self, right)

# ── shape manipulation ──────────────────────────────────────────────────────
def _m_chunk(self, chunks, dim=0):
    var d = _o_dim(dim, len(self.shape))
    var n = self.shape[d]
    var size = (n + chunks - 1) // chunks
    if size == 0:
        size = 1
    var out = []
    var s = 0
    while s < n:
        var e = s + size
        if e > n:
            e = n
        out.append(_t_slice(self, d, s, e, 1))
        s = e
    return tuple(out)

def _m_split(self, split_size, dim=0):
    var d = _o_dim(dim, len(self.shape))
    var n = self.shape[d]
    var out = []
    if type(split_size) == "list" or type(split_size) == "tuple":
        var s = 0
        var i = 0
        while i < len(split_size):
            out.append(_t_slice(self, d, s, s + split_size[i], 1))
            s = s + split_size[i]
            i = i + 1
        if s != n:
            raise RuntimeError("split_with_sizes expects split_sizes to sum exactly to " + str(n) + " (input tensor's size at dimension " + str(d) + "), but got split_sizes=" + str(list(split_size)))
        return tuple(out)
    var s2 = 0
    while s2 < n:
        var e = s2 + split_size
        if e > n:
            e = n
        out.append(_t_slice(self, d, s2, e, 1))
        s2 = e
    return tuple(out)

def _m_tensor_split(self, indices_or_sections, dim=0):
    var d = _o_dim(dim, len(self.shape))
    var n = self.shape[d]
    var out = []
    if type(indices_or_sections) == "list" or type(indices_or_sections) == "tuple":
        var prev = 0
        var i = 0
        while i <= len(indices_or_sections):
            var e = n
            if i < len(indices_or_sections):
                e = indices_or_sections[i]
                if e > n:
                    e = n
            if e < prev:
                e = prev
            out.append(_t_slice(self, d, prev, e, 1))
            prev = e
            i = i + 1
        return tuple(out)
    var k = indices_or_sections
    var base = n // k
    var extra = n % k
    var s = 0
    var j = 0
    while j < k:
        var sz = base
        if j < extra:
            sz = sz + 1
        out.append(_t_slice(self, d, s, s + sz, 1))
        s = s + sz
        j = j + 1
    return tuple(out)

def _m_unbind(self, dim=0):
    var d = _o_dim(dim, len(self.shape))
    var out = []
    var i = 0
    while i < self.shape[d]:
        out.append(_m_squeeze(_t_index_select(self, d, [i]), d))
        i = i + 1
    return tuple(out)

def _m_flip(self, *dims):
    var dl = _o_shape_args(dims)
    var r = self
    var i = 0
    while i < len(dl):
        var d = _o_dim(dl[i], len(self.shape))
        var n = self.shape[d]
        var rev = []
        var j = n - 1
        while j >= 0:
            rev.append(j)
            j = j - 1
        r = _t_index_select(r, d, rev)
        i = i + 1
    return r

def _m_fliplr(self):
    return _m_flip(self, 1)

def _m_flipud(self):
    return _m_flip(self, 0)

def _m_roll(self, shifts, dims=none):
    if dims == none:
        var flat = _t_reshape(self, [-1])
        var r = _m_roll(flat, shifts, 0)
        return _t_reshape(r, self.shape)
    var sl = _o_list(shifts)
    var dl = _o_list(dims)
    var r2 = self
    var i = 0
    while i < len(dl):
        var d = _o_dim(dl[i], len(self.shape))
        var n = self.shape[d]
        var sh = sl[i] % n if n > 0 else 0
        var idx = []
        var j = 0
        while j < n:
            idx.append((j - sh) % n)
            j = j + 1
        r2 = _t_index_select(r2, d, idx)
        i = i + 1
    return r2

def _m_rot90(self, k=1, dims=[0, 1]):
    var kk = k % 4
    var a = dims[0]
    var b = dims[1]
    if kk == 0:
        return self
    if kk == 1:
        return _m_flip(self.transpose(a, b), a)
    if kk == 2:
        return _m_flip(self, a, b)
    return self.transpose(a, b) if false else _m_flip(_m_flip(self, a).transpose(a, b), a) if false else _m_flip(self.transpose(a, b), b)

var _o_tri_cache = {}

def _o_tri_mask(rows, cols, diagonal, lower):
    var key = str(rows) + "," + str(cols) + "," + str(diagonal) + "," + str(lower)
    if _o_tri_cache.has_key(key):
        return _o_tri_cache[key]
    var d = []
    var i = 0
    while i < rows:
        var j = 0
        while j < cols:
            var keep = false
            if lower:
                keep = (j - i) <= diagonal
            else:
                keep = (j - i) >= diagonal
            if keep:
                d.append(1.0)
            else:
                d.append(0.0)
            j = j + 1
        i = i + 1
    var m = Tensor(tensor(d), false, [rows, cols])
    _o_bool(m)
    if len(_o_tri_cache) > 64:
        _o_tri_cache.clear()
    _o_tri_cache[key] = m
    return m

def _m_tril(self, diagonal=0):
    var s = self.shape
    var m = _o_tri_mask(s[len(s) - 2], s[len(s) - 1], diagonal, true)
    return _t_where(m, self, Tensor(0.0))

def _m_triu(self, diagonal=0):
    var s = self.shape
    var m = _o_tri_mask(s[len(s) - 2], s[len(s) - 1], diagonal, false)
    return _t_where(m, self, Tensor(0.0))

def _o_diag_indices(rows, cols, offset):
    var out = []
    var i = 0
    while i < rows:
        var j = i + offset
        if j >= 0 and j < cols:
            out.append(i * cols + j)
        i = i + 1
    return out

def _m_diagonal(self, offset=0, dim1=0, dim2=1):
    var nd = len(self.shape)
    var a = _o_dim(dim1, nd)
    var b = _o_dim(dim2, nd)
    var order = []
    var i = 0
    while i < nd:
        if i != a and i != b:
            order.append(i)
        i = i + 1
    order.append(a)
    order.append(b)
    var p = _t_permute(self, order)
    var sh = p.shape
    var rows = sh[nd - 2]
    var cols = sh[nd - 1]
    var lead = sh[0:nd - 2]
    var flat = _t_reshape(p, lead + [rows * cols])
    var idx = _o_diag_indices(rows, cols, offset)
    return _t_index_select(flat, nd - 2, idx)

def _m_trace(self):
    return _t_reduce("sum", _m_diagonal(self), none, false, 1.0)

def _m_diag(self, diagonal=0):
    if len(self.shape) == 2:
        return _m_diagonal(self, diagonal, 0, 1)
    var n = self.shape[0]
    var m = n + abs(diagonal)
    var idx = [n] * (m * m)
    var i = 0
    while i < n:
        var r = i
        var c = i + diagonal
        if diagonal < 0:
            r = i - diagonal
            c = i
        idx[r * m + c] = i
        i = i + 1
    var padded = _t_cat([self, Tensor(tensor([0.0]), false, [1])], 0)
    return _t_reshape(_t_index_select(padded, 0, idx), [m, m])

def _m_diag_embed(self, offset=0, dim1=-2, dim2=-1):
    var n = self.shape[len(self.shape) - 1]
    var m = n + abs(offset)
    var lead = self.shape[0:len(self.shape) - 1]
    var idx = [n] * (m * m)
    var i = 0
    while i < n:
        var r = i
        var c = i + offset
        if offset < 0:
            r = i - offset
            c = i
        idx[r * m + c] = i
        i = i + 1
    var z = _o_zeros(lead + [1])
    var padded = _t_cat([self, z], len(lead))
    var sel = _t_index_select(padded, len(lead), idx)
    var r2 = _t_reshape(sel, lead + [m, m])
    var nd = len(r2.shape)
    var d1 = _o_dim(dim1, nd)
    var d2 = _o_dim(dim2, nd)
    if d1 == nd - 2 and d2 == nd - 1:
        return r2
    return _m_movedim(r2, [nd - 2, nd - 1], [d1, d2])

def _m_repeat(self, *sizes):
    var rs = _o_shape_args(sizes)
    var r = self
    var nd = len(rs)
    if nd < len(self.shape):
        raise RuntimeError("Number of dimensions of repeat dims can not be smaller than number of dimensions of tensor")
    var lead = nd - len(self.shape)
    if lead > 0:
        r = _t_reshape(r, [1] * lead + self.shape)
    var d = 0
    while d < nd:
        if rs[d] != 1:
            var parts = []
            var k = 0
            while k < rs[d]:
                parts.append(r)
                k = k + 1
            if rs[d] == 0:
                r = _t_slice(r, d, 0, 0, 1)
            else:
                r = _t_cat(parts, d)
        d = d + 1
    return r

def _m_tile(self, *dims):
    var ds = _o_shape_args(dims)
    var nd = len(self.shape)
    if len(ds) < nd:
        ds = [1] * (nd - len(ds)) + ds
    return _m_repeat(self, ds)

def _m_repeat_interleave(self, repeats, dim=none):
    var t = self
    var d = 0
    if dim == none:
        t = _t_reshape(self, [-1])
    else:
        d = _o_dim(dim, len(self.shape))
    var n = t.shape[d]
    var idx = []
    if isinstance(repeats, Tensor) and len(repeats.shape) > 0:
        var rl = [int(v) for v in _t_flat(repeats.data)]
        if len(rl) == 1:
            rl = rl * n
        var i = 0
        while i < n:
            var k = 0
            while k < rl[i]:
                idx.append(i)
                k = k + 1
            i = i + 1
    else:
        var rr = int(_o_scalar_of(repeats))
        var i2 = 0
        while i2 < n:
            var k2 = 0
            while k2 < rr:
                idx.append(i2)
                k2 = k2 + 1
            i2 = i2 + 1
    return _t_index_select(t, d, idx)

def _o_atleast(t, nd):
    var x = _t_wrap(t)
    var s = x.shape
    if nd == 1 and len(s) == 0:
        return _t_reshape(x, [1])
    if nd == 2:
        if len(s) == 0:
            return _t_reshape(x, [1, 1])
        if len(s) == 1:
            return _t_reshape(x, [1, s[0]])
    if nd == 3:
        if len(s) == 0:
            return _t_reshape(x, [1, 1, 1])
        if len(s) == 1:
            return _t_reshape(x, [1, s[0], 1])
        if len(s) == 2:
            return _t_reshape(x, [s[0], s[1], 1])
    return x

def _o_hstack(tensors):
    var ts = [_o_atleast(t, 1) for t in tensors]
    if len(ts[0].shape) == 1:
        return _t_cat(ts, 0)
    return _t_cat(ts, 1)

def _o_vstack(tensors):
    return _t_cat([_o_atleast(t, 2) for t in tensors], 0)

def _o_dstack(tensors):
    return _t_cat([_o_atleast(t, 3) for t in tensors], 2)

def _o_column_stack(tensors):
    var ts = []
    var i = 0
    while i < len(tensors):
        var t = _t_wrap(tensors[i])
        if len(t.shape) <= 1:
            t = _t_reshape(t, [-1, 1])
        ts.append(t)
        i = i + 1
    return _t_cat(ts, 1)

def _o_broadcast_tensors(tensors):
    var ts = [_t_wrap(t) for t in tensors]
    var shp = _o_bshape([t.shape for t in ts])
    var out = []
    var i = 0
    while i < len(ts):
        var t = ts[i]
        if t.shape != shp:
            t = _t_expand(t, shp)
        out.append(t)
        i = i + 1
    return tuple(out)

def _o_meshgrid(tensors, indexing="ij"):
    var ts = [_t_wrap(t) for t in tensors]
    var n = len(ts)
    var sizes = [t.shape[0] if len(t.shape) > 0 else 1 for t in ts]
    var swap = indexing == "xy" and n >= 2
    var osz = sizes
    if swap:
        osz = [sizes[1], sizes[0]] + sizes[2:]
    var out = []
    var i = 0
    while i < n:
        var pos = i
        if swap and i < 2:
            pos = 1 - i
        var shp = [1] * n
        shp[pos] = sizes[i]
        out.append(_t_expand(_t_reshape(ts[i], shp), osz))
        i = i + 1
    return tuple(out)

def _m_narrow_copy(self, dim, start, length):
    return _t_slice(self, dim, start, start + length, 1).clone()

# ── reductions and statistics ───────────────────────────────────────────────
def _o_minmax(self, name, dim, keepdim):
    if dim == none:
        return _t_reduce(name, self, none, false, 1.0)
    if isinstance(dim, Tensor):
        return _t_bin(name, self, dim)
    var d = _o_dim(dim, len(self.shape))
    var vals = _t_reduce(name, self, d, keepdim, 1.0)
    var am = "argmax"
    if name == "min":
        am = "argmin"
    var idx = _o_int(_t_reduce(am, self.detach(), d, keepdim, 1.0))
    return _o_named(vals, idx)

def _m_max(self, dim=none, keepdim=false):
    return _o_minmax(self, "max", dim, keepdim)

def _m_min(self, dim=none, keepdim=false):
    return _o_minmax(self, "min", dim, keepdim)

def _m_aminmax(self, dim=none, keepdim=false):
    return (_t_reduce("min", self, dim, keepdim, 1.0), _t_reduce("max", self, dim, keepdim, 1.0))

def _m_nansum(self, dim=none, keepdim=false):
    return _t_reduce("sum", _t_where(_t_un("isnan", self), Tensor(0.0), self), dim, keepdim, 1.0)

def _m_nanmean(self, dim=none, keepdim=false):
    var ok = _t_bin("eq", _t_un("isnan", self.detach()), Tensor(0.0))
    var s = _t_reduce("sum", _t_where(ok, self, Tensor(0.0)), dim, keepdim, 1.0)
    var c = _t_reduce("sum", ok, dim, keepdim, 1.0)
    return _t_bin("div", s, c)

def _m_var_mean(self, dim=none, correction=1, keepdim=false, unbiased=none):
    var c = correction
    if unbiased != none:
        c = 1 if unbiased else 0
    return (_t_reduce("var", self, dim, keepdim, float(c)), _t_reduce("mean", self, dim, keepdim, 1.0))

def _m_std_mean(self, dim=none, correction=1, keepdim=false, unbiased=none):
    var c = correction
    if unbiased != none:
        c = 1 if unbiased else 0
    return (_t_reduce("std", self, dim, keepdim, float(c)), _t_reduce("mean", self, dim, keepdim, 1.0))

def _m_var2(self, dim=none, keepdim=false, correction=1, unbiased=none):
    # var(unbiased=False) / var(dim, keepdim) / var(correction=0)
    var c = correction
    var dm = dim
    var kd = keepdim
    if type(dim) == "bool":
        c = 1 if dim else 0
        dm = none
    elif unbiased != none:
        c = 1 if unbiased else 0
    return _t_reduce("var", self, dm, kd, float(c))

def _m_std2(self, dim=none, keepdim=false, correction=1, unbiased=none):
    var c = correction
    var dm = dim
    if type(dim) == "bool":
        c = 1 if dim else 0
        dm = none
    elif unbiased != none:
        c = 1 if unbiased else 0
    return _t_reduce("std", self, dm, keepdim, float(c))

def _m_norm2(self, dim=none, keepdim=false, p=2):
    var pp = p
    if pp == "fro":
        pp = 2
    if dim == none:
        if pp == 2:
            return _t_un("sqrt", _t_reduce("sum", _t_un("square", self), none, false, 1.0))
        if pp == 1:
            return _t_reduce("sum", _t_un("abs", self), none, false, 1.0)
        if pp == float("inf") or pp == "inf":
            return _t_reduce("max", _t_un("abs", self), none, false, 1.0)
        return _t_bin("pow", _t_reduce("sum", _t_bin("pow", _t_un("abs", self), Tensor(float(pp))), none, false, 1.0), Tensor(1.0 / float(pp)))
    if pp == 2:
        return _t_un("sqrt", _t_reduce("sum", _t_un("square", self), dim, keepdim, 1.0))
    if pp == 1:
        return _t_reduce("sum", _t_un("abs", self), dim, keepdim, 1.0)
    if pp == float("inf"):
        return _t_reduce("max", _t_un("abs", self), dim, keepdim, 1.0)
    return _t_bin("pow", _t_reduce("sum", _t_bin("pow", _t_un("abs", self), Tensor(float(pp))), dim, keepdim, 1.0), Tensor(1.0 / float(pp)))

def _m_trapezoid(self, x=none, dx=1.0, dim=-1):
    var d = _o_dim(dim, len(self.shape))
    var n = self.shape[d]
    var left = _t_slice(self, d, 0, n - 1, 1)
    var right = _t_slice(self, d, 1, n, 1)
    var avg = _t_bin("mul", _t_bin("add", left, right), Tensor(0.5))
    if x == none:
        return _t_bin("mul", _t_reduce("sum", avg, d, false, 1.0), Tensor(float(dx)))
    var xx = _t_wrap(x)
    var w = _t_bin("sub", _t_slice(xx, len(xx.shape) - 1, 1, n, 1), _t_slice(xx, len(xx.shape) - 1, 0, n - 1, 1))
    return _t_reduce("sum", _t_bin("mul", avg, w), d, false, 1.0)

def _m_cumulative_trapezoid(self, x=none, dx=1.0, dim=-1):
    var d = _o_dim(dim, len(self.shape))
    var n = self.shape[d]
    var left = _t_slice(self, d, 0, n - 1, 1)
    var right = _t_slice(self, d, 1, n, 1)
    var avg = _t_bin("mul", _t_bin("add", left, right), Tensor(0.5))
    if x == none:
        return _o_cum("sum", _t_bin("mul", avg, Tensor(float(dx))), d)
    var xx = _t_wrap(x)
    var w = _t_bin("sub", _t_slice(xx, len(xx.shape) - 1, 1, n, 1), _t_slice(xx, len(xx.shape) - 1, 0, n - 1, 1))
    return _o_cum("sum", _t_bin("mul", avg, w), d)

def _m_cross(self, other, dim=none):
    var d = dim
    if d == none:
        d = 0
        var i = 0
        while i < len(self.shape):
            if self.shape[i] == 3:
                d = i
                break
            i = i + 1
    var a0 = _t_index_select(self, d, [0])
    var a1 = _t_index_select(self, d, [1])
    var a2 = _t_index_select(self, d, [2])
    var o = _t_wrap(other)
    var b0 = _t_index_select(o, d, [0])
    var b1 = _t_index_select(o, d, [1])
    var b2 = _t_index_select(o, d, [2])
    var c0 = _t_bin("sub", _t_bin("mul", a1, b2), _t_bin("mul", a2, b1))
    var c1 = _t_bin("sub", _t_bin("mul", a2, b0), _t_bin("mul", a0, b2))
    var c2 = _t_bin("sub", _t_bin("mul", a0, b1), _t_bin("mul", a1, b0))
    return _t_cat([c0, c1, c2], d)

def _m_kron(self, other):
    var a = self
    var b = _t_wrap(other)
    var nd = len(a.shape)
    if len(b.shape) > nd:
        nd = len(b.shape)
    var sa = [1] * (nd - len(a.shape)) + a.shape
    var sb = [1] * (nd - len(b.shape)) + b.shape
    var ia = []
    var ib = []
    var os = []
    var i = 0
    while i < nd:
        ia.append(sa[i])
        ia.append(1)
        ib.append(1)
        ib.append(sb[i])
        os.append(sa[i] * sb[i])
        i = i + 1
    var r = _t_bin("mul", _t_reshape(a, ia), _t_reshape(b, ib))
    return _t_reshape(r, os)

def _m_tensordot(self, other, dims=2):
    var a = self
    var b = _t_wrap(other)
    var da = []
    var db = []
    if type(dims) == "int":
        var k = 0
        while k < dims:
            da.append(len(a.shape) - dims + k)
            db.append(k)
            k = k + 1
    else:
        da = _o_list(dims[0])
        db = _o_list(dims[1])
    var i = 0
    while i < len(da):
        da[i] = _o_dim(da[i], len(a.shape))
        db[i] = _o_dim(db[i], len(b.shape))
        i = i + 1
    var fa = []
    i = 0
    while i < len(a.shape):
        var u = false
        var j = 0
        while j < len(da):
            if da[j] == i:
                u = true
            j = j + 1
        if not u:
            fa.append(i)
        i = i + 1
    var fb = []
    i = 0
    while i < len(b.shape):
        var u2 = false
        var j2 = 0
        while j2 < len(db):
            if db[j2] == i:
                u2 = true
            j2 = j2 + 1
        if not u2:
            fb.append(i)
        i = i + 1
    var pa = _t_permute(a, fa + da)
    var pb = _t_permute(b, db + fb)
    var kk = 1
    i = 0
    while i < len(da):
        kk = kk * a.shape[da[i]]
        i = i + 1
    var ra = [a.shape[d] for d in fa]
    var rb = [b.shape[d] for d in fb]
    var m = _t_matmul(_t_reshape(pa, [_o_prod(ra), kk]), _t_reshape(pb, [kk, _o_prod(rb)]))
    return _t_reshape(m, ra + rb)

def _m_cdist(self, other, p=2.0):
    var x2 = _t_wrap(other)
    var diff = _t_bin("sub", _m_unsqueeze(self, -2), _m_unsqueeze(x2, -3))
    if p == 2.0 or p == 2:
        return _t_un("sqrt", _t_reduce("sum", _t_un("square", diff), -1, false, 1.0))
    if p == 1.0 or p == 1:
        return _t_reduce("sum", _t_un("abs", diff), -1, false, 1.0)
    return _t_bin("pow", _t_reduce("sum", _t_bin("pow", _t_un("abs", diff), Tensor(float(p))), -1, false, 1.0), Tensor(1.0 / float(p)))

def _m_dist(self, other, p=2):
    return _m_norm2(_t_bin("sub", self, _t_wrap(other)), none, false, p)

def _o_pairwise_distance(x1, x2, p=2.0, eps=0.000001, keepdim=false):
    var diff = _t_bin("add", _t_bin("sub", _t_wrap(x1), _t_wrap(x2)), Tensor(float(eps)))
    return _m_norm2(diff, -1, keepdim, p)

def _o_cosine_similarity(x1, x2, dim=1, eps=0.00000001):
    var a = _t_wrap(x1)
    var b = _t_wrap(x2)
    var d = _o_dim(dim, len(a.shape) if len(a.shape) >= len(b.shape) else len(b.shape))
    var dot = _t_reduce("sum", _t_bin("mul", a, b), d, false, 1.0)
    var na = _t_un("sqrt", _t_reduce("sum", _t_un("square", a), d, false, 1.0))
    var nb = _t_un("sqrt", _t_reduce("sum", _t_un("square", b), d, false, 1.0))
    var den = _t_bin("mul", _t_uns("clamp_min", na, float(eps)), _t_uns("clamp_min", nb, float(eps)))
    return _t_bin("div", dot, den)

def _m_addmm(self, m1, m2, beta=1, alpha=1):
    var p = _t_matmul(_t_wrap(m1), _t_wrap(m2))
    if alpha != 1:
        p = _t_bin("mul", p, Tensor(float(alpha)))
    var b = self
    if beta != 1:
        b = _t_bin("mul", b, Tensor(float(beta)))
    return _t_bin("add", b, p)

def _m_addmv(self, mat, vec, beta=1, alpha=1):
    return _m_addmm(self, mat, vec, beta, alpha)

def _m_addr(self, v1, v2, beta=1, alpha=1):
    var o = _t_bin("mul", _m_unsqueeze(_t_wrap(v1), 1), _m_unsqueeze(_t_wrap(v2), 0))
    if alpha != 1:
        o = _t_bin("mul", o, Tensor(float(alpha)))
    var b = self
    if beta != 1:
        b = _t_bin("mul", b, Tensor(float(beta)))
    return _t_bin("add", b, o)

def _m_baddbmm(self, b1, b2, beta=1, alpha=1):
    return _m_addmm(self, b1, b2, beta, alpha)

def _m_addbmm(self, b1, b2, beta=1, alpha=1):
    var p = _t_reduce("sum", _t_matmul(_t_wrap(b1), _t_wrap(b2)), 0, false, 1.0)
    if alpha != 1:
        p = _t_bin("mul", p, Tensor(float(alpha)))
    var b = self
    if beta != 1:
        b = _t_bin("mul", b, Tensor(float(beta)))
    return _t_bin("add", b, p)

def _m_chain_matmul(self, *rest):
    var r = self
    var i = 0
    while i < len(rest):
        r = _t_matmul(r, rest[i])
        i = i + 1
    return r

def _m_matrix_power(self, n):
    if n == 0:
        var k = self.shape[len(self.shape) - 1]
        var e = nt_eye(k, none)
        return Tensor(e[0], false, e[1])
    var base = self
    var e2 = n
    if n < 0:
        base = _o_inverse(self)
        e2 = 0 - n
    var result = none
    var cur = base
    while e2 > 0:
        if e2 % 2 == 1:
            if result == none:
                result = cur
            else:
                result = _t_matmul(result, cur)
        e2 = e2 // 2
        if e2 > 0:
            cur = _t_matmul(cur, cur)
    return result

# _o_inverse(a) is defined in linalg.ny
# ── dtype-ish conversions ───────────────────────────────────────────────────
# nytorch computes in float64; the integer/bool "dtypes" are tags that also
# round/threshold the values the way a cast would.
def _m_float(self):
    var r = _t_new1(self.data, self.shape, self)
    if r.requires_grad:
        def _bw(g):
            self._acc(g)
        r._bw = _bw
    return r

def _m_double(self):
    return _m_float(self)

def _m_half(self):
    return _m_float(self)

def _m_bfloat16(self):
    return _m_float(self)

def _m_long(self):
    var r = _t_un("trunc", self.detach())
    return _o_int(r)

def _m_int(self):
    return _m_long(self)

def _m_short(self):
    return _m_long(self)

def _m_bool_cast(self):
    return _o_bool(_t_bin("ne", self.detach(), Tensor(0.0)))

def _m_to(self, *args, **kw):
    var dt = kw.get("dtype", none)
    var i = 0
    while i < len(args):
        var a = args[i]
        if isinstance(a, _DType):
            dt = a
        elif isinstance(a, Tensor):
            dt = a._dtype_obj()
        i = i + 1
    if dt == none:
        return self
    return _o_cast(self, dt)

def _o_cast(t, dt):
    if dt.kind == "bool":
        return _m_bool_cast(t)
    if dt.kind == "int":
        return _m_long(t)
    return _m_float(t)

def _m_type(self, dtype=none):
    if dtype == none:
        return "torch." + _m_dtype(self).tname
    return _m_to(self, dtype)

def _m_type_as(self, other):
    return _o_cast(self, other._dtype_obj())

def _m_cpu(self):
    return self

def _m_cuda(self, *a, **kw):
    return self

def _m_numpy(self):
    return self.tolist()

def _m_pin_memory(self):
    return self

def _m_share_memory_(self):
    return self

class _DType:
    def __init__(self, name, kind, bits):
        self.tname = name
        self.kind = kind
        self.bits = bits
    def __repr__(self):
        return "torch." + self.tname
    def __str__(self):
        return "torch." + self.tname
    def is_floating_point(self):
        return self.kind == "float"
    def itemsize(self):
        return self.bits // 8

def _m_dtype(self):
    return self._dtype_obj()

def _m_dtype_obj(self):
    if self._dtype == "bool":
        return torch_bool
    if self._dtype == "int64":
        return torch_int64
    return torch_float64

var torch_float16 = _DType("float16", "float", 16)
var torch_bfloat16 = _DType("bfloat16", "float", 16)
var torch_float32 = _DType("float32", "float", 32)
var torch_float64 = _DType("float64", "float", 64)
var torch_int8 = _DType("int8", "int", 8)
var torch_uint8 = _DType("uint8", "int", 8)
var torch_int16 = _DType("int16", "int", 16)
var torch_int32 = _DType("int32", "int", 32)
var torch_int64 = _DType("int64", "int", 64)
var torch_bool = _DType("bool", "bool", 8)

class _Device:
    def __init__(self, kind, index=none):
        self.type = kind
        self.index = index
    def __repr__(self):
        return "device(type='" + self.type + "')"
    def __str__(self):
        return self.type

var _o_cpu = _Device("cpu")

def _m_device(self):
    return _o_cpu

def _m_is_leaf(self):
    return self._prev == none or not self.requires_grad

def _m_is_floating_point(self):
    return self._dtype == none

def _m_is_complex(self):
    return false

def _m_is_contiguous(self):
    return true

def _m_element_size(self):
    return 8

def _m_nelement(self):
    return _o_prod(self.shape)

def _m_stride(self, dim=none):
    var st = []
    var s = 1
    var i = len(self.shape) - 1
    while i >= 0:
        st.append(s)
        s = s * self.shape[i]
        i = i - 1
    st.reverse()
    if dim != none:
        return st[_o_dim(dim, len(st))]
    return tuple(st)

def _m_storage_offset(self):
    return 0

def _m_data_ptr(self):
    return id(self.data)

def _m_new_tensor(self, data, requires_grad=false):
    return Tensor(data, requires_grad)

def _m_new_zeros(self, *size, requires_grad=false):
    var s = _o_shape_args(size)
    var t = _o_zeros(s)
    t.requires_grad = requires_grad
    return t

def _m_new_ones(self, *size, requires_grad=false):
    var s = _o_shape_args(size)
    var t = _o_full(s, 1.0)
    t.requires_grad = requires_grad
    return t

def _m_new_full(self, size, fill_value, requires_grad=false):
    var s = _o_list(size)
    var t = _o_full(s, float(fill_value))
    t.requires_grad = requires_grad
    return t

def _m_new_empty(self, *size):
    return _o_zeros(_o_shape_args(size))

def _m_zeros_like(self):
    return _o_zeros(self.shape)

def _m_ones_like(self):
    return _o_full(self.shape, 1.0)

def _m_register_hook(self, hook):
    # called with the gradient as it reaches this tensor; may return a
    # replacement.  Implemented by wrapping this node's backward.
    if not self.requires_grad:
        raise RuntimeError("cannot register a hook on a tensor that doesn't require gradient")
    if self._hooks == none:
        self._hooks = []
    self._hooks.append(hook)
    return _HookHandle(self, hook)

class _HookHandle:
    def __init__(self, t, h):
        self.t = t
        self.h = h
    def remove(self):
        var hs = self.t._hooks
        var k = 0
        while k < len(hs):
            if hs[k] == self.h:
                hs.pop(k)
                return
            k = k + 1

def _m_iter(self):
    if hasattr(self, "_mm") and self._mm != none:
        return iter(self._mm)
    if len(self.shape) == 0:
        raise TypeError("iteration over a 0-d tensor")
    return iter(_m_unbind(self, 0))

def _m_bool_truth(self):
    var n = _o_prod(self.shape)
    if n != 1:
        raise RuntimeError("Boolean value of Tensor with more than one value is ambiguous")
    return _t_flat(self.data)[0] != 0

def _m_contains(self, x):
    return _m_any(_t_bin("eq", self.detach(), _t_wrap(x))).item() != 0

def _m_index_op(self):
    return _o_pyint(self.item())

def _m_float_dunder(self):
    return _o_pyfloat(self.item())

def _m_int_dunder(self):
    return _o_pyint(self.item())

# element-wise operators
def _m_lt(self, o):
    return _o_bool(_t_bin("lt", self, _t_wrap(o)))
def _m_le(self, o):
    return _o_bool(_t_bin("le", self, _t_wrap(o)))
def _m_gt(self, o):
    return _o_bool(_t_bin("gt", self, _t_wrap(o)))
def _m_ge(self, o):
    return _o_bool(_t_bin("ge", self, _t_wrap(o)))
def _m_eq(self, o):
    return _o_bool(_t_bin("eq", self, _t_wrap(o)))
def _m_ne(self, o):
    return _o_bool(_t_bin("ne", self, _t_wrap(o)))
def _m_mod(self, o):
    return _m_remainder(self, o)
def _m_rmod(self, o):
    return _m_remainder(_t_wrap(o), self)
def _m_floordiv(self, o):
    return _t_un("floor", _t_bin("div", self, _t_wrap(o)))
def _m_rfloordiv(self, o):
    return _t_un("floor", _t_bin("div", _t_wrap(o), self))
def _m_rpow(self, o):
    return _t_bin("pow", _t_wrap(o), self)
def _m_rmatmul(self, o):
    return _t_matmul(_t_wrap(o), self)
def _m_abs_op(self):
    return _t_un("abs", self)
def _m_invert(self):
    return _m_bitwise_not(self)
def _m_and(self, o):
    return _m_bitwise_and(self, o)
def _m_or(self, o):
    return _m_bitwise_or(self, o)
def _m_xor(self, o):
    return _m_bitwise_xor(self, o)
def _m_lshift(self, o):
    return _m_bitwise_left_shift(self, o)
def _m_rshift(self, o):
    return _m_bitwise_right_shift(self, o)
def _m_pos(self):
    return self
def _m_rtruediv(self, o):
    return _t_bin("div", _t_wrap(o), self)

def _m_unfold(self, dimension, size, step):
    var d = _o_dim(dimension, len(self.shape))
    var n = self.shape[d]
    if size > n:
        raise RuntimeError("maximum size for tensor at dimension " + str(d) + " is " + str(n) + " but size is " + str(size))
    var nw = (n - size) // step + 1
    var idx = []
    var w = 0
    while w < nw:
        var k = 0
        while k < size:
            idx.append(w * step + k)
            k = k + 1
        w = w + 1
    var g = _t_index_select(self, d, idx)
    var s = self.shape
    var r = _t_reshape(g, s[0:d] + [nw, size] + s[d + 1:])
    var order = list(range(len(r.shape)))
    var moved = order[0:d + 1] + order[d + 2:] + [d + 1]
    return _t_permute(r, moved)

def _m_is_cuda(self):
    return false

def _o_ip_index_put(sh, indices, values, accumulate=false):
    return _m_index_put(sh, indices, values, accumulate)

def _m_masked_fill_op(self, mask, value):
    return _m_masked_fill(self, mask, value)

def _m_where_method(self, cond, other):
    return _t_where(cond, self, other)

# ── in-place named ops ──────────────────────────────────────────────────────
def _o_ip_add(sh, other, alpha=1):
    var o = _t_wrap(other)
    if alpha != 1:
        o = _t_bin("mul", o, Tensor(float(alpha)))
    return _t_bin("add", sh, o)

def _o_ip_sub(sh, other, alpha=1):
    var o = _t_wrap(other)
    if alpha != 1:
        o = _t_bin("mul", o, Tensor(float(alpha)))
    return _t_bin("sub", sh, o)

def _o_ip_mul(sh, other):
    return _t_bin("mul", sh, _t_wrap(other))

def _o_ip_div(sh, other, rounding_mode=none):
    var q = _t_bin("div", sh, _t_wrap(other))
    if rounding_mode == "floor":
        return _t_un("floor", q)
    if rounding_mode == "trunc":
        return _t_un("trunc", q)
    return q

def _o_ip_pow(sh, e):
    return _t_bin("pow", sh, _t_wrap(e))

def _o_ip_clamp(sh, min=none, max=none):
    return _m_clamp2(sh, min, max)

def _o_ip_zero(sh):
    return _t_bin("mul", sh.detach(), Tensor(0.0))

def _o_ip_fill(sh, value):
    var v = _t_wrap(value)
    return _t_bin("add", _t_bin("mul", sh.detach(), Tensor(0.0)), v)

def _o_ip_copy(sh, src):
    var s = _t_wrap(src)
    return _t_bin("add", _t_bin("mul", sh.detach(), Tensor(0.0)), s)

def _o_ip_masked_fill(sh, mask, value):
    return _m_masked_fill(sh, mask, value)

def _o_ip_lerp(sh, end, weight):
    return _m_lerp(sh, end, weight)

def _o_ip_addcmul(sh, a, b, value=1):
    return _m_addcmul(sh, a, b, value)

def _o_ip_addcdiv(sh, a, b, value=1):
    return _m_addcdiv(sh, a, b, value)

def _o_ip_neg(sh):
    return _t_un("neg", sh)

def _o_ip_index_add(sh, dim, index, source, alpha=1):
    return _m_index_add(sh, dim, index, source, alpha)

def _o_ip_scatter(sh, dim, index, src, reduce=none):
    return _m_scatter(sh, dim, index, src, reduce)

def _o_ip_scatter_add(sh, dim, index, src):
    return _o_scatter_t(sh, dim, index, src, "add")

def _o_ip_index_fill(sh, dim, index, value):
    return _m_index_fill(sh, dim, index, value)

def _o_ip_index_copy(sh, dim, index, src):
    return _m_index_copy(sh, dim, index, src)

def _o_ip_tril(sh, diagonal=0):
    return _m_tril(sh, diagonal)

def _o_ip_triu(sh, diagonal=0):
    return _m_triu(sh, diagonal)

def _o_ip_remainder(sh, o):
    return _m_remainder(sh, o)

def _o_ip_fmod(sh, o):
    return _t_bin("fmod", sh, _t_wrap(o))

def _o_ip_clamp_min(sh, v):
    return _m_clamp_min(sh, v)

def _o_ip_clamp_max(sh, v):
    return _m_clamp_max(sh, v)

def _o_ip_put(sh, index, source, accumulate=false):
    return _m_put(sh, index, source, accumulate)

def _o_ip_masked_scatter(sh, mask, source):
    return _m_masked_scatter(sh, mask, source)

def _m_normal_(self, mean=0.0, std=1.0):
    var d = nt_normal(_o_prod(self.shape), float(mean), float(std))
    if type(self.data) == "list":
        nt_copy_(self.data, d)
    else:
        self.data = d[0]
    return self

def _m_uniform_(self, a=0.0, b=1.0):
    var d = nt_uniform(_o_prod(self.shape), float(a), float(b))
    if type(self.data) == "list":
        nt_copy_(self.data, d)
    else:
        self.data = d[0]
    return self

def _m_bernoulli_(self, p=0.5):
    var u = nt_rand([_o_prod(self.shape)])
    var d = []
    var i = 0
    while i < len(u):
        if u[i] < p:
            d.append(1.0)
        else:
            d.append(0.0)
        i = i + 1
    if type(self.data) == "list":
        nt_copy_(self.data, tensor(d))
    else:
        self.data = d[0]
    return self

def _m_random_(self, low=0, high=none):
    var lo = low
    var hi = high
    if hi == none:
        lo = 0
        hi = low
    var d = nt_randint(lo, hi, [_o_prod(self.shape)])
    if type(self.data) == "list":
        nt_copy_(self.data, d)
    else:
        self.data = d[0]
    return self

def _m_exponential_(self, lambd=1.0):
    var u = nt_rand([_o_prod(self.shape)])
    var d = []
    var i = 0
    while i < len(u):
        d.append(0.0 - log(1.0 - u[i]) / lambd)
        i = i + 1
    if type(self.data) == "list":
        nt_copy_(self.data, tensor(d))
    else:
        self.data = d[0]
    return self

def _m_squeeze_(self, dim=none):
    var r = _m_squeeze(self, dim)
    self.shape = r.shape
    return self

def _m_unsqueeze_(self, dim):
    var r = _m_unsqueeze(self, dim)
    self.shape = r.shape
    return self

def _m_transpose_(self, a, b):
    return _o_adopt_view(self, self.transpose(a, b))

def _o_adopt_view(self, r):
    self.data = r.data
    self.shape = r.shape
    return self

def _m_t_(self):
    return _o_adopt_view(self, self.t())

def _m_resize_(self, *size):
    var s = _o_shape_args(size)
    var n = _o_prod(s)
    var d = _t_flat(self.data)
    if n > len(d):
        d = d + [0.0] * (n - len(d))
    else:
        d = d[0:n]
    self.data = _t_fix(tensor(d), s)
    self.shape = s
    return self

def _m_set_(self, other):
    self.data = other.data
    self.shape = other.shape
    return self

# ── installation ────────────────────────────────────────────────────────────
def _o_install_tensor_methods():
    var table = {
        "reshape": _m_reshape, "view": _m_view, "permute": _m_permute, "expand": _m_expand,
        "expand_as": _m_expand_as, "view_as": _m_view_as, "unflatten": _m_unflatten,
        "swapaxes": _m_swapaxes, "swapdims": _m_swapaxes, "movedim": _m_movedim, "moveaxis": _m_movedim,
        "_dtype_obj": _m_dtype_obj, "squeeze": _m_squeeze, "unsqueeze": _m_unsqueeze, "flatten": _m_flatten,
        "ravel": _m_ravel, "reshape_as": _m_reshape_as,
        "__getitem__": _m_getitem, "__setitem__": _m_setitem,
        "remainder": _m_remainder, "hypot": _m_hypot, "logaddexp": _m_logaddexp, "logaddexp2": _m_logaddexp2,
        "copysign": _m_copysign, "xlogy": _m_xlogy, "lerp": _m_lerp, "addcmul": _m_addcmul, "addcdiv": _m_addcdiv,
        "float_power": _m_float_power, "heaviside": _m_heaviside, "deg2rad": _m_deg2rad, "rad2deg": _m_rad2deg,
        "nan_to_num": _m_nan_to_num, "sgn": _m_sgn, "positive": _m_positive,
        "clamp_min": _m_clamp_min, "clamp_max": _m_clamp_max, "clamp": _m_clamp2, "clip": _m_clamp2,
        "logical_and": _m_logical_and, "logical_or": _m_logical_or, "logical_not": _m_logical_not, "logical_xor": _m_logical_xor,
        "bitwise_and": _m_bitwise_and, "bitwise_or": _m_bitwise_or, "bitwise_xor": _m_bitwise_xor,
        "bitwise_not": _m_bitwise_not, "bitwise_left_shift": _m_bitwise_left_shift, "bitwise_right_shift": _m_bitwise_right_shift,
        "isclose": _m_isclose, "all": _m_all, "any": _m_any, "count_nonzero": _m_count_nonzero,
        "nonzero": _m_nonzero, "argwhere": _m_nonzero,
        "masked_fill": _m_masked_fill, "masked_select": _m_masked_select, "masked_scatter": _m_masked_scatter,
        "gather": _m_gather, "take_along_dim": _m_take_along_dim, "scatter": _m_scatter, "scatter_add": _m_scatter_add,
        "scatter_reduce": _m_scatter_reduce, "index_add": _m_index_add, "index_copy": _m_index_copy,
        "index_fill": _m_index_fill, "take": _m_take, "put": _m_put, "index_put": _m_index_put, "unfold": _m_unfold, "where": _m_where1,
        "cumsum": _m_cumsum, "cumprod": _m_cumprod, "cummax": _m_cummax, "cummin": _m_cummin,
        "logcumsumexp": _m_logcumsumexp, "diff": _m_diff,
        "argsort": _m_argsort, "sort": _m_sort, "msort": _m_msort, "topk": _m_topk, "kthvalue": _m_kthvalue,
        "median": _m_median, "nanmedian": _m_nanmedian, "mode": _m_mode, "unique": _m_unique,
        "unique_consecutive": _m_unique_consecutive, "bincount": _m_bincount, "histc": _m_histc,
        "chunk": _m_chunk, "split": _m_split, "tensor_split": _m_tensor_split, "unbind": _m_unbind,
        "flip": _m_flip, "fliplr": _m_fliplr, "flipud": _m_flipud, "roll": _m_roll, "rot90": _m_rot90,
        "tril": _m_tril, "triu": _m_triu, "diagonal": _m_diagonal, "trace": _m_trace, "diag": _m_diag,
        "diag_embed": _m_diag_embed, "repeat": _m_repeat, "tile": _m_tile, "repeat_interleave": _m_repeat_interleave,
        "narrow_copy": _m_narrow_copy,
        "max": _m_max, "min": _m_min, "aminmax": _m_aminmax, "nansum": _m_nansum, "nanmean": _m_nanmean,
        "var_mean": _m_var_mean, "std_mean": _m_std_mean, "var": _m_var2, "std": _m_std2, "norm": _m_norm2,
        "cross": _m_cross, "kron": _m_kron, "tensordot": _m_tensordot, "cdist": _m_cdist, "dist": _m_dist,
        "addmm": _m_addmm, "addmv": _m_addmv, "addr": _m_addr, "baddbmm": _m_baddbmm, "addbmm": _m_addbmm,
        "matrix_power": _m_matrix_power,
        "float": _m_float, "double": _m_double, "half": _m_half, "bfloat16": _m_bfloat16,
        "long": _m_long, "int": _m_int, "short": _m_short, "bool": _m_bool_cast, "to": _m_to, "type": _m_type,
        "type_as": _m_type_as, "cpu": _m_cpu, "cuda": _m_cuda, "numpy": _m_numpy, "pin_memory": _m_pin_memory,
        "share_memory_": _m_share_memory_,
        "is_floating_point": _m_is_floating_point, "is_complex": _m_is_complex, "is_contiguous": _m_is_contiguous,
        "element_size": _m_element_size, "nelement": _m_nelement, "stride": _m_stride,
        "storage_offset": _m_storage_offset, "data_ptr": _m_data_ptr,
        "new_tensor": _m_new_tensor, "new_zeros": _m_new_zeros, "new_ones": _m_new_ones, "new_full": _m_new_full,
        "new_empty": _m_new_empty, "register_hook": _m_register_hook,
        "__float__": _m_float_dunder, "__int__": _m_int_dunder, "__iter__": _m_iter, "__bool__": _m_bool_truth, "__contains__": _m_contains, "__index__": _m_index_op,
        "__lt__": _m_lt, "__le__": _m_le, "__gt__": _m_gt, "__ge__": _m_ge,
        "__mod__": _m_mod, "__rmod__": _m_rmod, "__floordiv__": _m_floordiv, "__rfloordiv__": _m_rfloordiv,
        "__rpow__": _m_rpow, "__rmatmul__": _m_rmatmul, "__abs__": _m_abs_op, "__invert__": _m_invert,
        "__and__": _m_and, "__or__": _m_or, "__xor__": _m_xor, "__lshift__": _m_lshift, "__rshift__": _m_rshift,
        "__pos__": _m_pos, "__rtruediv__": _m_rtruediv, "__rdiv__": _m_rtruediv,
        "lt": _m_lt, "le": _m_le, "gt": _m_gt, "ge": _m_ge, "eq": _m_eq, "ne": _m_ne,
        "less": _m_lt, "less_equal": _m_le, "greater": _m_gt, "greater_equal": _m_ge, "not_equal": _m_ne,
        "normal_": _m_normal_, "uniform_": _m_uniform_, "bernoulli_": _m_bernoulli_, "random_": _m_random_,
        "exponential_": _m_exponential_, "squeeze_": _m_squeeze_, "unsqueeze_": _m_unsqueeze_,
        "transpose_": _m_transpose_, "t_": _m_t_, "resize_": _m_resize_, "set_": _m_set_
    }
    var keys = list(table.keys())
    var i = 0
    while i < len(keys):
        var k = keys[i]
        if table[k] != none:
            setattr(Tensor, k, table[k])
        i = i + 1
    # properties are plain methods here; `x.T`, `x.shape`, `x.dtype` are read
    # as attributes by the instance hook below (see _T_props)
    var ip = {
        "add_": _o_ip_add, "sub_": _o_ip_sub, "mul_": _o_ip_mul, "div_": _o_ip_div, "pow_": _o_ip_pow,
        "clamp_": _o_ip_clamp, "clip_": _o_ip_clamp, "zero_": _o_ip_zero, "fill_": _o_ip_fill, "copy_": _o_ip_copy,
        "masked_fill_": _o_ip_masked_fill, "lerp_": _o_ip_lerp, "addcmul_": _o_ip_addcmul, "addcdiv_": _o_ip_addcdiv,
        "neg_": _o_ip_neg, "index_add_": _o_ip_index_add, "scatter_": _o_ip_scatter, "scatter_add_": _o_ip_scatter_add,
        "index_fill_": _o_ip_index_fill, "index_copy_": _o_ip_index_copy, "tril_": _o_ip_tril, "triu_": _o_ip_triu,
        "remainder_": _o_ip_remainder, "fmod_": _o_ip_fmod, "clamp_min_": _o_ip_clamp_min, "clamp_max_": _o_ip_clamp_max,
        "put_": _o_ip_put, "index_put_": _o_ip_index_put, "masked_scatter_": _o_ip_masked_scatter
    }
    var ik = list(ip.keys())
    i = 0
    while i < len(ik):
        setattr(Tensor, ik[i], _o_mk_inplace(ip[ik[i]]))
        i = i + 1

def _o_install_torch_ns():
    # torch.f(t, *args, **kw) -> t.f(*args, **kw) for every method listed
    setattr(_Torch, "norm", _o_torch_norm)
    var names = ["cumsum", "cumprod", "cummax", "cummin", "logcumsumexp", "diff", "argsort", "sort", "msort", "topk",
        "kthvalue", "median", "nanmedian", "mode", "unique", "unique_consecutive", "bincount", "histc", "chunk", "split",
        "tensor_split", "unbind", "flip", "fliplr", "flipud", "roll", "rot90", "tril", "triu", "diagonal", "trace", "diag",
        "diag_embed", "repeat_interleave", "tile", "gather", "take_along_dim", "scatter", "scatter_add", "scatter_reduce",
        "index_add", "index_copy", "index_fill", "take", "index_put", "masked_fill", "masked_select", "masked_scatter",
        "nonzero", "argwhere", "all", "any", "count_nonzero", "isclose", "logical_and", "logical_or", "logical_not",
        "logical_xor", "bitwise_and", "bitwise_or", "bitwise_xor", "bitwise_not", "bitwise_left_shift", "bitwise_right_shift",
        "remainder", "hypot", "logaddexp", "logaddexp2", "copysign", "xlogy", "lerp", "addcmul", "addcdiv", "float_power",
        "heaviside", "deg2rad", "rad2deg", "nan_to_num", "sgn", "positive", "clamp_min", "clamp_max", "aminmax", "nansum", "nanmean",
        "var_mean", "std_mean", "kron", "tensordot", "cross", "addmm", "addmv", "addr", "baddbmm", "addbmm", "matrix_power",
        "swapaxes", "swapdims", "movedim", "moveaxis", "ravel", "unflatten", "atan2", "arctan2", "fmod", "floor_divide",
        "lt", "le", "gt", "ge", "eq", "ne", "less", "less_equal", "greater", "greater_equal", "not_equal",
        "squeeze", "unsqueeze", "flatten", "reshape", "permute", "transpose", "clone", "detach", "t", "narrow", "select",
        "pow", "square", "mm", "bmm", "mv", "dot", "outer", "prod", "argmin", "amin", "amax", "logsumexp", "var", "std",
        "dist", "cdist", "broadcast_to", "index_select", "sum", "mean", "max", "min", "clip", "clamp", "is_floating_point",
        "is_complex", "sigmoid", "relu"]
    var i = 0
    while i < len(names):
        var nm = names[i]
        setattr(_Torch, nm, _o_mk_tmethod(nm))
        i = i + 1

def _o_torch_norm(self, t, p="fro", dim=none, keepdim=false):
    return _m_norm2(_t_wrap(t), dim, keepdim, p)

def _o_mk_tmethod(nm):
    def f(self, t, *args, **kw):
        var x = _t_wrap(t)
        return getattr(x, nm)(*args, **kw)
    return f

_o_install_unary()
_o_install_binary()
_o_install_tensor_methods()
_o_install_torch_ns()

# repr by dtype tag: ints and bools print as such
def _o_fmt(v, tag):
    if tag == "int64":
        return str(int(v))
    if tag == "bool":
        if v != 0:
            return "true"
        return "false"
    return str(v)

def _o_repr_rec(d, s, dim, off, tag):
    if dim == len(s):
        return [_o_fmt(d[off], tag), off + 1]
    var parts = []
    var i = 0
    var o = off
    while i < s[dim]:
        var r = _o_repr_rec(d, s, dim + 1, o, tag)
        parts.append(r[0])
        o = r[1]
        i = i + 1
    var sep = ", "
    if dim < len(s) - 1:
        sep = ",\n" + (" " * (8 + dim))
    return ["[" + sep.join(parts) + "]", o]

def _m_repr(self):
    var s = self.shape
    var body = ""
    var tag = self._dtype
    if len(s) == 0:
        body = _o_fmt(self.data, tag)
    else:
        body = _o_repr_rec(self.data, s, 0, 0, tag)[0]
    var tail = ")"
    if self.requires_grad:
        tail = ", requires_grad=true)"
    return "tensor(" + body + tail

Tensor.__repr__ = _m_repr
Tensor.__str__ = _m_repr
Tensor.to_string = _m_repr

# properties (read as attributes, as in PyTorch)
Tensor.T = property(_m_T)
Tensor.mT = property(_m_mT)
Tensor.dtype = property(_m_dtype)
Tensor.device = property(_m_device)
Tensor.is_cuda = property(_m_is_cuda)
Tensor.is_leaf = property(_m_is_leaf)

# ── creation functions with PyTorch's calling forms ─────────────────────────
def _tc_size(args):
    return _o_shape_args(args)

def _tc_zeros(self, *size, requires_grad=false, dtype=none, device=none, out=none, layout=none, pin_memory=false):
    var s = _tc_size(size)
    var t = _o_zeros(s)
    t.requires_grad = requires_grad
    return _tc_cast(t, dtype)

def _tc_ones(self, *size, requires_grad=false, dtype=none, device=none, out=none, layout=none, pin_memory=false):
    var s = _tc_size(size)
    var t = _o_full(s, 1.0)
    t.requires_grad = requires_grad
    return _tc_cast(t, dtype)

def _tc_empty(self, *size, requires_grad=false, dtype=none, device=none, out=none, layout=none, pin_memory=false):
    return _tc_zeros(self, *size, requires_grad=requires_grad, dtype=dtype)

def _tc_cast(t, dtype):
    if dtype == none:
        return t
    var r = _o_cast(t.detach(), dtype)
    r.requires_grad = t.requires_grad
    return r

def _tc_full(self, size, fill_value, requires_grad=false, dtype=none, device=none):
    var t = _o_full(_o_list(size), float(fill_value))
    t.requires_grad = requires_grad
    return _tc_cast(t, dtype)

def _tc_rand(self, *size, requires_grad=false, dtype=none, device=none, generator=none):
    var s = _tc_size(size)
    var t = Tensor(_t_fix(nt_rand(s), s), requires_grad, s)
    return t

def _tc_randn(self, *size, requires_grad=false, dtype=none, device=none, generator=none):
    var s = _tc_size(size)
    var t = Tensor(_t_fix(nt_randn(s), s), requires_grad, s)
    return t

def _tc_randint(self, low, high=none, size=none, dtype=none, device=none, generator=none):
    var lo = low
    var hi = high
    var sz = size
    if size == none:
        # randint(high, size)
        sz = high
        hi = low
        lo = 0
    var s = _o_list(sz)
    return _o_int(Tensor(_t_fix(nt_randint(lo, hi, s), s), false, s))

def _tc_randperm(self, n, dtype=none, device=none, generator=none):
    return _o_int(Tensor(nt_randperm(n), false, [n]))

def _tc_like(self, t, fill, requires_grad=false, dtype=none):
    var r = _o_full(t.shape, fill)
    r.requires_grad = requires_grad
    return _tc_cast(r, dtype)

def _tc_zeros_like(self, t, requires_grad=false, dtype=none, device=none):
    return _tc_like(self, _t_wrap(t), 0.0, requires_grad, dtype)

def _tc_ones_like(self, t, requires_grad=false, dtype=none, device=none):
    return _tc_like(self, _t_wrap(t), 1.0, requires_grad, dtype)

def _tc_empty_like(self, t, requires_grad=false, dtype=none, device=none):
    return _tc_like(self, _t_wrap(t), 0.0, requires_grad, dtype)

def _tc_full_like(self, t, fill_value, requires_grad=false, dtype=none, device=none):
    return _tc_like(self, _t_wrap(t), float(fill_value), requires_grad, dtype)

def _tc_rand_like(self, t, requires_grad=false, dtype=none, device=none):
    var s = _t_wrap(t).shape
    return Tensor(_t_fix(nt_rand(s), s), requires_grad, s)

def _tc_randn_like(self, t, requires_grad=false, dtype=none, device=none):
    var s = _t_wrap(t).shape
    return Tensor(_t_fix(nt_randn(s), s), requires_grad, s)

def _tc_randint_like(self, t, low, high=none, dtype=none, device=none):
    var s = _t_wrap(t).shape
    return _tc_randint(self, low, high, s)

def _tc_logspace(self, start, end, steps, base=10.0, dtype=none, device=none, requires_grad=false):
    var lin = nt_linspace(start, end, steps)
    var d = nt_binary("pow", float(base), [], lin, [steps])[0]
    return Tensor(d, requires_grad, [steps])

def _tc_arange(self, start, end=none, step=1, dtype=none, device=none, requires_grad=false):
    var a = start
    var b = end
    if end == none:
        a = 0
        b = start
    var d = nt_arange(a, b, step)
    var t = Tensor(d, requires_grad, [len(d)])
    return _tc_cast(t, dtype)

def _tc_linspace(self, start, end, steps, dtype=none, device=none, requires_grad=false):
    return Tensor(nt_linspace(start, end, steps), requires_grad, [steps])

def _tc_eye(self, n, m=none, dtype=none, device=none, requires_grad=false):
    var r = nt_eye(n, m)
    return Tensor(r[0], requires_grad, r[1])

def _tc_tensor(self, data, dtype=none, device=none, requires_grad=false, pin_memory=false):
    var t = data
    if isinstance(data, Tensor):
        t = Tensor(data.data if type(data.data) != "list" else list(data.data), requires_grad, data.shape)
        t._dtype = data._dtype
    else:
        t = Tensor(data, requires_grad)
    return _tc_cast(t, dtype)

def _tc_as_tensor(self, data, dtype=none, device=none):
    return _tc_cast(_t_wrap(data), dtype)

def _tc_normal(self, mean=0.0, std=1.0, size=none, generator=none):
    if isinstance(mean, Tensor) or isinstance(std, Tensor):
        var m = _t_wrap(mean)
        var sd = _t_wrap(std)
        var shp = _o_bshape([m.shape, sd.shape])
        var z = Tensor(_t_fix(nt_randn(shp), shp), false, shp)
        return _t_bin("add", m, _t_bin("mul", z, sd))
    var s = _o_list(size)
    return Tensor(_t_fix(nt_normal(_o_prod(s), float(mean), float(std)), s), false, s)

def _tc_bernoulli(self, input, p=none, generator=none):
    var t = _t_wrap(input)
    var u = nt_rand(t.shape)
    var pr = t if p == none else _o_full(t.shape, float(p))
    return _t_bin("lt", Tensor(_t_fix(u, t.shape), false, t.shape), pr)

def _tc_multinomial(self, input, num_samples, replacement=false, generator=none):
    var w = _t_wrap(input)
    var two = len(w.shape) == 2
    var rows = [w] if not two else _m_unbind(w, 0)
    var out = []
    var r = 0
    while r < len(rows):
        var p = list(_t_flat(rows[r].data))
        var tot = 0.0
        var i = 0
        while i < len(p):
            tot = tot + p[i]
            i = i + 1
        var picks = []
        while len(picks) < num_samples:
            var u = nt_rand([1])[0] * tot
            var acc = 0.0
            var j = 0
            while j < len(p) - 1 and acc + p[j] <= u:
                acc = acc + p[j]
                j = j + 1
            if p[j] <= 0:
                j = 0
                while j < len(p) - 1 and p[j] <= 0:
                    j = j + 1
            picks.append(float(j))
            if not replacement:
                tot = tot - p[j]
                p[j] = 0.0
        out.append(picks)
        r = r + 1
    if two:
        var flat = []
        for row in out:
            flat = flat + row
        return _o_int(Tensor(tensor(flat), false, [len(out), num_samples]))
    return _o_int(Tensor(tensor(out[0]), false, [num_samples]))

def _tc_tril_indices(self, row, col, offset=0):
    var rs = []
    var cs = []
    var i = 0
    while i < row:
        var j = 0
        while j < col:
            if j - i <= offset:
                rs.append(float(i))
                cs.append(float(j))
            j = j + 1
        i = i + 1
    return _o_int(Tensor(tensor(rs + cs), false, [2, len(rs)]))

def _tc_triu_indices(self, row, col, offset=0):
    var rs = []
    var cs = []
    var i = 0
    while i < row:
        var j = 0
        while j < col:
            if j - i >= offset:
                rs.append(float(i))
                cs.append(float(j))
            j = j + 1
        i = i + 1
    return _o_int(Tensor(tensor(rs + cs), false, [2, len(rs)]))

def _tc_hstack(self, tensors):
    return _o_hstack(tensors)

def _tc_vstack(self, tensors):
    return _o_vstack(tensors)

def _tc_dstack(self, tensors):
    return _o_dstack(tensors)

def _tc_column_stack(self, tensors):
    return _o_column_stack(tensors)

def _tc_meshgrid(self, *tensors, indexing="ij"):
    var ts = tensors
    if len(ts) == 1 and (type(ts[0]) == "list" or type(ts[0]) == "tuple"):
        ts = ts[0]
    return _o_meshgrid(list(ts), indexing)

def _tc_broadcast_tensors(self, *tensors):
    var ts = tensors
    if len(ts) == 1 and (type(ts[0]) == "list" or type(ts[0]) == "tuple"):
        ts = ts[0]
    return _o_broadcast_tensors(list(ts))

def _tc_broadcast_shapes(self, *shapes):
    return _o_bshape([_o_list(s) for s in shapes])

def _tc_atleast_1d(self, t):
    return _o_atleast(t, 1)

def _tc_atleast_2d(self, t):
    return _o_atleast(t, 2)

def _tc_atleast_3d(self, t):
    return _o_atleast(t, 3)

def _tc_einsum(self, eq, *operands):
    var ops = operands
    if len(ops) == 1 and (type(ops[0]) == "list" or type(ops[0]) == "tuple"):
        ops = ops[0]
    var ds = []
    var ss = []
    var i = 0
    while i < len(ops):
        var t = _t_wrap(ops[i])
        ds.append(_t_flat(t.data))
        ss.append(t.shape)
        i = i + 1
    var r = nt_einsum(eq, ds, ss)
    var out = _t_newn(_t_fix(r[0], r[1]), r[1], [_t_wrap(o) for o in ops])
    if out.requires_grad:
        # backward: contract the output gradient with the other operands
        var tens = [_t_wrap(o) for o in ops]
        var lhs = eq.split("->")[0].split(",")
        var rhs = eq.split("->")[1] if "->" in eq else _tc_implicit_out(lhs)
        def _bw(g):
            var gt = Tensor(g, false, out.shape)
            var k = 0
            while k < len(tens):
                if tens[k].requires_grad:
                    var parts = [rhs]
                    var args = [gt]
                    var m = 0
                    while m < len(tens):
                        if m != k:
                            parts.append(lhs[m])
                            args.append(Tensor(tens[m].data, false, tens[m].shape))
                        m = m + 1
                    var e2 = ",".join(parts) + "->" + lhs[k]
                    var dd = []
                    var sh = []
                    for a in args:
                        dd.append(_t_flat(a.data))
                        sh.append(a.shape)
                    var rr = nt_einsum(e2, dd, sh)
                    tens[k]._acc(_t_fix(rr[0], rr[1]))
                k = k + 1
        out._bw = _bw
    return out

def _tc_implicit_out(lhs):
    var counts = {}
    for term in lhs:
        for ch in term:
            counts[ch] = counts.get(ch, 0) + 1
    var letters = sorted([c for c in counts.keys() if counts[c] == 1])
    return "".join(letters)

def _tc_equal(self, a, b):
    return _t_wrap(a).equal(_t_wrap(b))

def _tc_cosine_similarity(self, x1, x2, dim=1, eps=0.00000001):
    return _o_cosine_similarity(x1, x2, dim, eps)

def _tc_pairwise_distance(self, x1, x2, p=2.0, eps=0.000001, keepdim=false):
    return _o_pairwise_distance(x1, x2, p, eps, keepdim)

def _tc_inner(self, a, b):
    var x = _t_wrap(a)
    var y = _t_wrap(b)
    if len(x.shape) == 0 or len(y.shape) == 0:
        return _t_bin("mul", x, y)
    return _m_tensordot(x, y, ([len(x.shape) - 1], [len(y.shape) - 1]))

def _tc_numel(self, t):
    return _o_prod(_t_wrap(t).shape)

def _tc_cov(self, input, correction=1, fweights=none, aweights=none):
    var x = _t_wrap(input)
    if len(x.shape) == 1:
        x = _m_unsqueeze(x, 0)
    var n = x.shape[1]
    var mu = _t_reduce("mean", x, 1, true, 1.0)
    var xc = _t_bin("sub", x, mu)
    return _t_bin("div", _t_matmul(xc, _t_permute(xc, [1, 0])), Tensor(float(n - correction)))

def _tc_corrcoef(self, input):
    var c = _tc_cov(self, input)
    var d = _t_un("sqrt", _m_diagonal(c))
    return _t_bin("div", _t_bin("div", c, _m_unsqueeze(d, 1)), _m_unsqueeze(d, 0))

def _tc_block_diag(self, *tensors):
    var ts = [_o_atleast(t, 2) for t in tensors]
    var rows = 0
    var cols = 0
    for t in ts:
        rows = rows + t.shape[0]
        cols = cols + t.shape[1]
    var r0 = 0
    var c0 = 0
    var parts = []
    for t in ts:
        var left = _o_zeros([t.shape[0], c0])
        var right = _o_zeros([t.shape[0], cols - c0 - t.shape[1]])
        parts.append(_t_cat([left, t, right], 1))
        c0 = c0 + t.shape[1]
    return _t_cat(parts, 0)

def _tc_cartesian_prod(self, *tensors):
    var g = _o_meshgrid(list(tensors), "ij")
    return _t_stack([_t_reshape(x, [-1]) for x in g], 1)

def _tc_combinations(self, input, r=2, with_replacement=false):
    var x = _t_wrap(input)
    var n = x.shape[0]
    var idx = []
    def rec(start, cur):
        if len(cur) == r:
            idx.append(list(cur))
            return
        var i = start
        while i < n:
            cur.append(i)
            rec(i if with_replacement else i + 1, cur)
            cur.pop()
            i = i + 1
    rec(0, [])
    if len(idx) == 0:
        return _o_zeros([0, r])
    var cols = []
    var c = 0
    while c < r:
        cols.append(_t_index_select(x, 0, [row[c] for row in idx]))
        c = c + 1
    return _t_stack(cols, 1)

def _tc_gradient(self, input, spacing=1.0, dim=none, edge_order=1):
    var x = _t_wrap(input)
    var dims = list(range(len(x.shape))) if dim == none else _o_list(dim)
    var outs = []
    for d in dims:
        var n = x.shape[d]
        var h = float(spacing)
        var mid = _t_bin("div", _t_bin("sub", _t_slice(x, d, 2, n, 1), _t_slice(x, d, 0, n - 2, 1)), Tensor(2.0 * h))
        var first = _t_bin("div", _t_bin("sub", _t_slice(x, d, 1, 2, 1), _t_slice(x, d, 0, 1, 1)), Tensor(h))
        var last = _t_bin("div", _t_bin("sub", _t_slice(x, d, n - 1, n, 1), _t_slice(x, d, n - 2, n - 1, 1)), Tensor(h))
        outs.append(_t_cat([first, mid, last], d))
    return tuple(outs)

def _tc_histogram(self, input, bins, range=none, weight=none, density=false):
    var x = _t_wrap(input)
    var d = _t_flat(x.data)
    var lo = 0.0
    var hi = 1.0
    if range != none:
        lo = float(range[0])
        hi = float(range[1])
    else:
        lo = d[0]
        hi = d[0]
        for v in d:
            if v < lo:
                lo = v
            if v > hi:
                hi = v
    var edges = nt_linspace(lo, hi, bins + 1)
    var counts = [0.0] * bins
    var w = none if weight == none else _t_flat(_t_wrap(weight).data)
    var i = 0
    while i < len(d):
        var v = d[i]
        if v >= lo and v <= hi:
            var b = int((v - lo) / (hi - lo) * bins)
            if b >= bins:
                b = bins - 1
            counts[b] = counts[b] + (1.0 if w == none else w[i])
        i = i + 1
    var h = Tensor(tensor(counts), false, [bins])
    if density:
        var tot = 0.0
        for c in counts:
            tot = tot + c
        var width = (hi - lo) / bins
        h = _t_bin("div", h, Tensor(tot * width))
    return _NamedTuple2(h, Tensor(edges, false, [bins + 1]), "hist", "bin_edges")

def _o_install_creation():
    var table = {
        "zeros": _tc_zeros, "ones": _tc_ones, "empty": _tc_empty, "full": _tc_full, "rand": _tc_rand,
        "randn": _tc_randn, "randint": _tc_randint, "randperm": _tc_randperm, "zeros_like": _tc_zeros_like,
        "ones_like": _tc_ones_like, "empty_like": _tc_empty_like, "full_like": _tc_full_like,
        "rand_like": _tc_rand_like, "randn_like": _tc_randn_like, "randint_like": _tc_randint_like,
        "logspace": _tc_logspace, "arange": _tc_arange, "linspace": _tc_linspace, "eye": _tc_eye,
        "tensor": _tc_tensor, "as_tensor": _tc_as_tensor, "normal": _tc_normal, "bernoulli": _tc_bernoulli,
        "multinomial": _tc_multinomial, "tril_indices": _tc_tril_indices, "triu_indices": _tc_triu_indices,
        "hstack": _tc_hstack, "vstack": _tc_vstack, "dstack": _tc_dstack, "column_stack": _tc_column_stack,
        "meshgrid": _tc_meshgrid, "broadcast_tensors": _tc_broadcast_tensors, "broadcast_shapes": _tc_broadcast_shapes,
        "atleast_1d": _tc_atleast_1d, "atleast_2d": _tc_atleast_2d, "atleast_3d": _tc_atleast_3d,
        "einsum": _tc_einsum, "inner": _tc_inner, "ger": _o_mk_tmethod("outer"), "equal": _tc_equal, "cosine_similarity": _tc_cosine_similarity,
        "pairwise_distance": _tc_pairwise_distance, "numel": _tc_numel, "cov": _tc_cov, "corrcoef": _tc_corrcoef,
        "block_diag": _tc_block_diag, "cartesian_prod": _tc_cartesian_prod, "combinations": _tc_combinations,
        "gradient": _tc_gradient, "histogram": _tc_histogram
    }
    var ks = list(table.keys())
    var i = 0
    while i < len(ks):
        setattr(_Torch, ks[i], table[ks[i]])
        i = i + 1
    Tensor.searchsorted = _m_searchsorted
    Tensor.bucketize = _m_bucketize
    setattr(_Torch, "searchsorted", _tc_searchsorted)
    _Torch.bucketize = _tc_bucketize

def _tc_searchsorted(self, sorted_sequence, values, out_int32=false, right=false, side=none, sorter=none):
    return _m_searchsorted(_t_wrap(sorted_sequence), values, right, side)

def _tc_bucketize(self, input, boundaries, right=false, out_int32=false):
    return _m_bucketize(_t_wrap(input), boundaries, right)

_o_install_creation()
