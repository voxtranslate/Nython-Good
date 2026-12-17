# ─── nytorch torch_api ───────────────────────────────────────────────────────
# The namespaces PyTorch code reaches through (torch.nn, torch.nn.init,
# torch.nn.functional, torch.nn.utils, torch.optim, torch.optim.lr_scheduler,
# torch.utils.data, torch.autograd, torch.func), the data-loading classes,
# torch.nn.init, torch.autograd.{grad, Function, gradcheck, functional.*},
# torch.func.{grad, vmap, jacrev, jacfwd, hessian} and gradient checkpointing.
#
# Higher-order derivatives.  The backward kernels are native and not
# themselves differentiable, so create_graph=True is not offered.  What the
# second-order API (hessian, hvp, vhp, jacfwd) computes instead is a
# high-order central difference of the EXACT first-order gradient (the
# 4th-order stencil (-g(x+2h) + 8 g(x+h) - 8 g(x-h) + g(x-2h)) / 12h, with h
# scaled to the argument): about 1e-9 relative on smooth functions, which is
# what gradgradcheck-style tests need, and it costs 4 backward passes per
# input element rather than one differentiable-backward pass.

import "lib/nytorch/tensor.ny"
import "lib/nytorch/torch_ops.ny"
import "lib/nytorch/linalg.ny"
import "lib/nytorch/module.ny"
import "lib/nytorch/layers.ny"
import "lib/nytorch/optimizers.ny"
import "lib/nytorch/optim_api.ny"
import "lib/nytorch/data.ny"

# ── torch.nn.init ───────────────────────────────────────────────────────────
def _in_fans(t):
    var s = t.shape
    if len(s) < 2:
        raise ValueError("Fan in and fan out can not be computed for tensor with fewer than 2 dimensions")
    var rf = 1
    var i = 2
    while i < len(s):
        rf = rf * s[i]
        i = i + 1
    return [s[1] * rf, s[0] * rf]

def _in_fill(t, d):
    if type(t.data) == "list":
        nt_copy_(t.data, d)
    else:
        t.data = d[0]
    return t

def _in_calculate_gain(nonlinearity, param=none):
    if nonlinearity in ["linear", "conv1d", "conv2d", "conv3d", "conv_transpose1d", "conv_transpose2d", "conv_transpose3d", "sigmoid"]:
        return 1.0
    if nonlinearity == "tanh":
        return 5.0 / 3.0
    if nonlinearity == "relu":
        return sqrt(2.0)
    if nonlinearity == "leaky_relu":
        var slope = 0.01
        if param != none:
            slope = param
        return sqrt(2.0 / (1.0 + slope * slope))
    if nonlinearity == "selu":
        return 0.75
    raise ValueError("Unsupported nonlinearity " + str(nonlinearity))

def _in_uniform_(tensor, a=0.0, b=1.0):
    return _in_fill(tensor, nt_uniform(_t_numel(tensor.shape), float(a), float(b)))

def _in_normal_(tensor, mean=0.0, std=1.0):
    return _in_fill(tensor, nt_normal(_t_numel(tensor.shape), float(mean), float(std)))

def _in_constant_(tensor, val):
    return _in_fill(tensor, nt_full([_t_numel(tensor.shape)], float(val)))

def _in_zeros_(tensor):
    return _in_constant_(tensor, 0.0)

def _in_ones_(tensor):
    return _in_constant_(tensor, 1.0)

def _in_eye_(tensor):
    var r = tensor.shape[0]
    var c = tensor.shape[1]
    var d = [0.0] * (r * c)
    var i = 0
    while i < r and i < c:
        d[i * c + i] = 1.0
        i = i + 1
    return _in_fill(tensor, d)

def _in_dirac_(tensor, groups=1):
    var s = tensor.shape
    var d = [0.0] * _t_numel(s)
    var out_per = s[0] // groups
    var mn = out_per
    if s[1] < mn:
        mn = s[1]
    var sp = s[2:]
    var rf = 1
    var q = 0
    while q < len(sp):
        rf = rf * sp[q]
        q = q + 1
    var g = 0
    while g < groups:
        var i = 0
        while i < mn:
            var off = 0
            var stride = rf
            var k = 0
            var center = 0
            var st = rf
            while k < len(sp):
                st = st // sp[k]
                center = center + (sp[k] // 2) * st
                k = k + 1
            d[((g * out_per + i) * s[1] + i) * rf + center] = 1.0
            i = i + 1
        g = g + 1
    return _in_fill(tensor, d)

def _in_xavier_uniform_(tensor, gain=1.0):
    var f = _in_fans(tensor)
    var a = gain * sqrt(6.0 / (f[0] + f[1]))
    return _in_uniform_(tensor, -a, a)

def _in_xavier_normal_(tensor, gain=1.0):
    var f = _in_fans(tensor)
    return _in_normal_(tensor, 0.0, gain * sqrt(2.0 / (f[0] + f[1])))

def _in_kaiming_std(tensor, a, mode, nonlinearity):
    var f = _in_fans(tensor)
    var fan = f[0]
    if mode == "fan_out":
        fan = f[1]
    return _in_calculate_gain(nonlinearity, a) / sqrt(1.0 * fan)

def _in_kaiming_uniform_(tensor, a=0, mode="fan_in", nonlinearity="leaky_relu"):
    var std = _in_kaiming_std(tensor, a, mode, nonlinearity)
    var bound = sqrt(3.0) * std
    return _in_uniform_(tensor, -bound, bound)

def _in_kaiming_normal_(tensor, a=0, mode="fan_in", nonlinearity="leaky_relu"):
    return _in_normal_(tensor, 0.0, _in_kaiming_std(tensor, a, mode, nonlinearity))

def _in_trunc_normal_(tensor, mean=0.0, std=1.0, a=-2.0, b=2.0):
    # inverse-CDF sampling inside [a, b]
    var lo = 0.5 * (1.0 + nt_unary("erf", [(a - mean) / (std * sqrt(2.0))])[0])
    var hi = 0.5 * (1.0 + nt_unary("erf", [(b - mean) / (std * sqrt(2.0))])[0])
    var n = _t_numel(tensor.shape)
    var u = nt_uniform(n, 2.0 * lo - 1.0, 2.0 * hi - 1.0)
    var x = nt_unary("erfinv", u)
    var d = nt_binary("add", nt_binary("mul", x, [n], std * sqrt(2.0), [])[0], [n], mean, [])[0]
    d = nt_clamp(d, float(a), float(b))
    return _in_fill(tensor, d)

def _in_orthogonal_(tensor, gain=1.0):
    var rows = tensor.shape[0]
    var cols = _t_numel(tensor.shape) // rows
    var flat = nt_randn([rows, cols])
    var m = Tensor(flat, false, [rows, cols])
    if rows < cols:
        m = _t_permute(m, [1, 0])
    var qr = nt_linalg("qr", m.data, m.shape, none, none, "reduced")
    var q = qr[0][0]
    var r = qr[1][0]
    var qs = qr[0][1]
    var rs = qr[1][1]
    var k = rs[0]
    var c = rs[1]
    var qt = Tensor(q, false, qs)
    var i = 0
    var sg = []
    while i < k:
        var dv = r[i * c + i]
        if dv < 0:
            sg.append(-1.0)
        else:
            sg.append(1.0)
        i = i + 1
    qt = _t_bin("mul", qt, Tensor(_t_floats(sg), false, [k]))
    if rows < cols:
        qt = _t_permute(qt, [1, 0])
    return _in_fill(tensor, _t_flat(_t_bin("mul", qt, Tensor(float(gain))).data))

class _InitNS:
    def __init__(self):
        self.calculate_gain = _in_calculate_gain
        self.uniform_ = _in_uniform_
        self.normal_ = _in_normal_
        self.constant_ = _in_constant_
        self.zeros_ = _in_zeros_
        self.ones_ = _in_ones_
        self.eye_ = _in_eye_
        self.dirac_ = _in_dirac_
        self.xavier_uniform_ = _in_xavier_uniform_
        self.xavier_normal_ = _in_xavier_normal_
        self.kaiming_uniform_ = _in_kaiming_uniform_
        self.kaiming_normal_ = _in_kaiming_normal_
        self.trunc_normal_ = _in_trunc_normal_
        self.orthogonal_ = _in_orthogonal_
        self.xavier_uniform = _in_xavier_uniform_
        self.xavier_normal = _in_xavier_normal_
        self.kaiming_uniform = _in_kaiming_uniform_
        self.kaiming_normal = _in_kaiming_normal_
        self.normal = _in_normal_
        self.uniform = _in_uniform_
        self.constant = _in_constant_
        self.orthogonal = _in_orthogonal_

var init_ns = _InitNS()

# ── torch.utils.data ────────────────────────────────────────────────────────
class IterableDataset:
    def __iter__(self):
        raise NotImplementedError("IterableDataset needs __iter__")

class Subset:
    def __init__(self, dataset, indices):
        self.dataset = dataset
        self.indices = list(indices)
    def __getitem__(self, i):
        return self.dataset[self.indices[i]]
    def __len__(self):
        return len(self.indices)

class ConcatDataset:
    def __init__(self, datasets):
        self.datasets = list(datasets)
        self.cum = []
        var s = 0
        var i = 0
        while i < len(self.datasets):
            s = s + len(self.datasets[i])
            self.cum.append(s)
            i = i + 1
    def __len__(self):
        if len(self.cum) == 0:
            return 0
        return self.cum[len(self.cum) - 1]
    def __getitem__(self, idx):
        var i = idx
        if i < 0:
            i = i + len(self)
        if i < 0 or i >= len(self):
            raise IndexError("absolute value of index should not exceed dataset length")
        var d = 0
        while self.cum[d] <= i:
            d = d + 1
        var base = 0
        if d > 0:
            base = self.cum[d - 1]
        return self.datasets[d][i - base]

def random_split(dataset, lengths, generator=none):
    var n = len(dataset)
    var ls = list(lengths)
    var frac = false
    var tot = 0.0
    var i = 0
    while i < len(ls):
        tot = tot + ls[i]
        i = i + 1
    if abs(tot - 1.0) < 0.000000001 and n != 1:
        # fractions: floor each, then hand the remainder out round-robin
        var counts = [int(floor(f * n)) for f in ls]
        var rem = n - sum(counts)
        var k = 0
        while rem > 0:
            counts[k % len(counts)] = counts[k % len(counts)] + 1
            rem = rem - 1
            k = k + 1
        ls = counts
    var s = 0
    i = 0
    while i < len(ls):
        s = s + ls[i]
        i = i + 1
    if s != n:
        raise ValueError("Sum of input lengths does not equal the length of the input dataset!")
    var perm = [int(v) for v in nt_randperm(n)]
    var out = []
    var off = 0
    i = 0
    while i < len(ls):
        out.append(Subset(dataset, perm[off:off + ls[i]]))
        off = off + ls[i]
        i = i + 1
    return out

class Sampler:
    def __init__(self, data_source=none):
        self.data_source = data_source

class SequentialSampler(Sampler):
    def __init__(self, data_source):
        super().__init__(data_source)
    def __iter__(self):
        return iter(list(range(len(self.data_source))))
    def __len__(self):
        return len(self.data_source)

class RandomSampler(Sampler):
    def __init__(self, data_source, replacement=false, num_samples=none, generator=none):
        super().__init__(data_source)
        self.replacement = replacement
        self._num = num_samples
    def __len__(self):
        if self._num != none:
            return self._num
        return len(self.data_source)
    def __iter__(self):
        var n = len(self.data_source)
        var k = len(self)
        if self.replacement:
            return iter([int(v) for v in nt_randint(0, n, [k])])
        var p = [int(v) for v in nt_randperm(n)]
        if k <= n:
            return iter(p[0:k])
        var out = []
        while len(out) < k:
            out = out + [int(v) for v in nt_randperm(n)]
        return iter(out[0:k])

class SubsetRandomSampler(Sampler):
    def __init__(self, indices, generator=none):
        super().__init__(none)
        self.indices = list(indices)
    def __len__(self):
        return len(self.indices)
    def __iter__(self):
        var p = [int(v) for v in nt_randperm(len(self.indices))]
        return iter([self.indices[i] for i in p])

class WeightedRandomSampler(Sampler):
    def __init__(self, weights, num_samples, replacement=true, generator=none):
        super().__init__(none)
        self.weights = [float(w) for w in _t_flat(_t_wrap(weights).data)]
        self.num_samples = num_samples
        self.replacement = replacement
    def __len__(self):
        return self.num_samples
    def __iter__(self):
        var w = list(self.weights)
        var out = []
        var tot = sum(w)
        while len(out) < self.num_samples:
            var u = nt_rand([1])[0] * tot
            var acc = 0.0
            var j = 0
            while j < len(w) - 1 and acc + w[j] < u:
                acc = acc + w[j]
                j = j + 1
            out.append(j)
            if not self.replacement:
                tot = tot - w[j]
                w[j] = 0.0
        return iter(out)

class BatchSampler(Sampler):
    def __init__(self, sampler, batch_size, drop_last):
        super().__init__(none)
        self.sampler = sampler
        self.batch_size = batch_size
        self.drop_last = drop_last
    def __iter__(self):
        var batch = []
        var out = []
        for idx in self.sampler:
            batch.append(idx)
            if len(batch) == self.batch_size:
                out.append(batch)
                batch = []
        if len(batch) > 0 and not self.drop_last:
            out.append(batch)
        return iter(out)
    def __len__(self):
        var n = len(self.sampler)
        if self.drop_last:
            return n // self.batch_size
        return (n + self.batch_size - 1) // self.batch_size

def default_collate(batch):
    var first = batch[0]
    if isinstance(first, Tensor):
        return _t_stack(list(batch), 0)
    var k = type(first)
    if k == "int" or k == "float" or k == "bool":
        return Tensor(tensor([float(v) for v in batch]), false, [len(batch)])
    if k == "map":
        var out = {}
        var ks = list(first.keys())
        var i = 0
        while i < len(ks):
            out[ks[i]] = default_collate([b[ks[i]] for b in batch])
            i = i + 1
        return out
    if k == "list" or k == "tuple":
        var n = len(first)
        var cols = []
        var j = 0
        while j < n:
            cols.append(default_collate([b[j] for b in batch]))
            j = j + 1
        if k == "tuple":
            return tuple(cols)
        return cols
    return list(batch)

def _dl_raw_collate(batch):
    return default_collate(batch)

class _DLIter:
    def __init__(self, batches):
        self.batches = batches
        self.i = 0
    def __iter__(self):
        return self
    def __next__(self):
        if self.i >= len(self.batches):
            raise StopIteration()
        var b = self.batches[self.i]
        self.i = self.i + 1
        return b

def _dl_make(self):
    var ds = self.dataset
    var out = []
    if isinstance(ds, IterableDataset):
        var buf = []
        for item in ds:
            buf.append(item)
            if len(buf) == self.batch_size:
                out.append(self._collate(buf))
                buf = []
        if len(buf) > 0 and not self.drop_last:
            out.append(self._collate(buf))
        return out
    var bs = self.batch_sampler
    if bs == none:
        var smp = self.sampler
        if smp == none:
            if self.shuffle:
                smp = RandomSampler(ds)
            else:
                smp = SequentialSampler(ds)
        bs = BatchSampler(smp, self.batch_size, self.drop_last)
    if self.batch_size == none and self.batch_sampler == none:
        var smp2 = self.sampler if self.sampler != none else SequentialSampler(ds)
        for i in smp2:
            out.append(ds[i])
        return out
    for idx in bs:
        var items = []
        var q = 0
        while q < len(idx):
            items.append(ds[idx[q]])
            q = q + 1
        out.append(self._collate(items))
    return out

def _dl_init(self, dataset, batch_size=1, shuffle=false, sampler=none, batch_sampler=none, num_workers=0, collate_fn=none, pin_memory=false, drop_last=false, timeout=0, worker_init_fn=none, generator=none, prefetch_factor=none, persistent_workers=false):
    self.dataset = dataset
    self.batch_size = batch_size
    self.shuffle = shuffle
    self.sampler = sampler
    self.batch_sampler = batch_sampler
    self.drop_last = drop_last
    self.collate_fn = collate_fn
    self.num_workers = num_workers
    self.last = []

def _dl_collate(self, items):
    if self.collate_fn != none:
        return self.collate_fn(items)
    var legacy = isinstance(self.dataset, Dataset) and hasattr(self.dataset, "X") and self.dataset.X != none
    if legacy:
        return [[it[0] for it in items], [it[1] for it in items]]
    return default_collate(items)

def _dl_iter(self):
    var b = _dl_make(self)
    self.last = b
    return _DLIter(b)

def _dl_batches(self):
    var b = _dl_make(self)
    self.last = b
    return b

def _dl_len(self):
    if isinstance(self.dataset, IterableDataset):
        raise TypeError("object of type 'DataLoader' has no len() for an IterableDataset")
    if self.batch_sampler != none:
        return len(self.batch_sampler)
    var n = len(self.dataset)
    if self.sampler != none:
        n = len(self.sampler)
    if self.batch_size == none:
        return n
    if self.drop_last:
        return n // self.batch_size
    return (n + self.batch_size - 1) // self.batch_size

def _dl_getitem(self, i):
    if len(self.last) == 0:
        _dl_batches(self)
    return self.last[i]

def _dl_install():
    DataLoader.__init__ = _dl_init
    DataLoader._collate = _dl_collate
    DataLoader.__iter__ = _dl_iter
    DataLoader.batches = _dl_batches
    DataLoader.__len__ = _dl_len
    DataLoader.__getitem__ = _dl_getitem

_dl_install()

# ── torch.autograd ──────────────────────────────────────────────────────────
def _ag_list(x):
    if type(x) == "list" or type(x) == "tuple":
        return list(x)
    return [x]

def _ag_grad(outputs, inputs, grad_outputs=none, retain_graph=none, create_graph=false, allow_unused=false, is_grads_batched=false, materialize_grads=false):
    if create_graph:
        raise NotImplementedError("autograd.grad(create_graph=True): use torch.autograd.functional.hessian / hvp / jacobian for higher-order derivatives")
    var outs = _ag_list(outputs)
    var ins = _ag_list(inputs)
    var go = none
    if grad_outputs != none:
        go = _ag_list(grad_outputs)
    var seeds = []
    var i = 0
    while i < len(outs):
        var o = outs[i]
        if not o.requires_grad:
            raise RuntimeError("element " + str(i) + " of tensors does not require grad and does not have a grad_fn")
        if go != none and go[i] != none:
            seeds.append(_t_wrap(go[i]).data)
        else:
            if _t_numel(o.shape) != 1:
                raise RuntimeError("grad can be implicitly created only for scalar outputs")
            if len(o.shape) == 0:
                seeds.append(1.0)
            else:
                seeds.append(nt_full(o.shape, 1.0))
        i = i + 1
    var got = _t_backward_core(outs, seeds, false, ins, none)
    var res = []
    i = 0
    while i < len(ins):
        var g = got[i]
        if g == none:
            if not allow_unused and not materialize_grads:
                raise RuntimeError("One of the differentiated Tensors appears to not have been used in the graph. Set allow_unused=True if this is the desired behavior.")
            if materialize_grads:
                res.append(_o_zeros(ins[i].shape))
            else:
                res.append(none)
        else:
            res.append(Tensor(list(g) if type(g) == "list" else g, false, ins[i].shape))
        i = i + 1
    return tuple(res)

def _ag_backward(tensors, grad_tensors=none, retain_graph=none, create_graph=false, inputs=none):
    var ts = _ag_list(tensors)
    var gs = none
    if grad_tensors != none:
        gs = _ag_list(grad_tensors)
    var seeds = []
    var i = 0
    while i < len(ts):
        if gs != none and gs[i] != none:
            seeds.append(_t_wrap(gs[i]).data)
        elif len(ts[i].shape) == 0:
            seeds.append(1.0)
        else:
            seeds.append(nt_full(ts[i].shape, 1.0))
        i = i + 1
    _t_backward_core(ts, seeds, true, none, inputs)

# torch.autograd.Function: forward(ctx, *args) / backward(ctx, *grads)
class FunctionCtx:
    def __init__(self):
        self.saved_tensors = ()
        self.needs_input_grad = ()
        self.materialize_grads = true
        self._nondiff = []
    def save_for_backward(self, *tensors):
        self.saved_tensors = tensors
    def mark_non_differentiable(self, *tensors):
        self._nondiff = list(tensors)
    def set_materialize_grads(self, value):
        self.materialize_grads = value
    def mark_dirty(self, *tensors):
        pass

class Function:
    @classmethod
    def apply(cls, *args):
        var ctx = FunctionCtx()
        var ins = []
        var need = []
        var parents = []
        var i = 0
        while i < len(args):
            var a = args[i]
            if isinstance(a, Tensor):
                need.append(a.requires_grad and _grad_state[0])
                if a.requires_grad and _grad_state[0]:
                    parents.append(a)
                ins.append(Tensor(a.data, false, a.shape))
            else:
                need.append(false)
                ins.append(a)
            i = i + 1
        ctx.needs_input_grad = tuple(need)
        var prev = _grad_state[0]
        _grad_state[0] = false
        var res = none
        try:
            res = cls.forward(ctx, *ins)
        finally:
            _grad_state[0] = prev
        var multi = type(res) == "tuple" or type(res) == "list"
        var outs = list(res) if multi else [res]
        var wrapped = []
        var k = 0
        while k < len(outs):
            var o = outs[k]
            if isinstance(o, Tensor) and len(parents) > 0:
                var node = Tensor(o.data, true, o.shape)
                node._prev = parents
                var nd = false
                var q = 0
                while q < len(ctx._nondiff):
                    if ctx._nondiff[q] is o:
                        nd = true
                    q = q + 1
                if nd:
                    wrapped.append(Tensor(o.data, false, o.shape))
                else:
                    var idx = k
                    var oshape = o.shape
                    var nout = len(outs)
                    def _bw(g, idx=idx, oshape=oshape, nout=nout):
                        var grads = []
                        var m = 0
                        while m < nout:
                            if m == idx:
                                grads.append(Tensor(g, false, oshape))
                            else:
                                var os = outs[m].shape if isinstance(outs[m], Tensor) else []
                                grads.append(_o_zeros(os))
                            m = m + 1
                        var gi = cls.backward(ctx, *grads)
                        var gl = list(gi) if (type(gi) == "tuple" or type(gi) == "list") else [gi]
                        var p = 0
                        var ti = 0
                        while p < len(args):
                            if isinstance(args[p], Tensor) and need[p]:
                                var gg = gl[p] if p < len(gl) else none
                                if gg != none:
                                    args[p]._acc(_t_wrap(gg).data)
                            p = p + 1
                    node._bw = _bw
                    wrapped.append(node)
            else:
                wrapped.append(o)
            k = k + 1
        if multi:
            return tuple(wrapped)
        return wrapped[0]

# finite-difference gradient check (Richardson-free central differences)
def _ag_weights(n):
    var w = []
    var i = 0
    while i < n:
        w.append(0.3 + 0.1 * (i % 7))
        i = i + 1
    return w

def _ag_scalar(out):
    # a deterministic scalar projection of any output structure
    var outs = _ag_list(out)
    var total = Tensor(0.0)
    var i = 0
    while i < len(outs):
        var o = outs[i]
        if isinstance(o, Tensor):
            var n = _t_numel(o.shape)
            var w = Tensor(_t_fix(tensor(_ag_weights(n)), o.shape), false, o.shape)
            total = _t_bin("add", total, _t_reduce("sum", _t_bin("mul", o, w), none, false, 1.0))
        i = i + 1
    return total

def _ag_gradcheck(func, inputs, eps=0.000001, atol=0.00001, rtol=0.001, raise_exception=true, nondet_tol=0.0, check_undefined_grad=true, check_grad_dtypes=false, fast_mode=false):
    var ins = _ag_list(inputs)
    var leaves = []
    var i = 0
    while i < len(ins):
        if isinstance(ins[i], Tensor) and ins[i].requires_grad:
            leaves.append(i)
        i = i + 1
    var args = []
    i = 0
    while i < len(ins):
        args.append(ins[i])
        i = i + 1
    var out = func(*args)
    var s = _ag_scalar(out)
    var bad = ""
    var ok = true
    var li = 0
    while li < len(leaves):
        var x = ins[leaves[li]]
        x._g = none
        li = li + 1
    if s.requires_grad:
        s.backward()
    li = 0
    while li < len(leaves):
        var xt = ins[leaves[li]]
        var an = xt._g
        if an == none:
            an = nt_full(xt.shape, 0.0) if len(xt.shape) > 0 else 0.0
        var an_l = _t_flat(an)
        var base = _t_flat(xt.data)
        var n = len(base)
        var j = 0
        while j < n:
            var orig = base[j]
            var save = list(base)
            var up = list(save)
            up[j] = orig + eps
            xt.data = _t_fix(tensor(up), xt.shape)
            var fp = _ag_scalar(func(*ins)).item()
            var dn = list(save)
            dn[j] = orig - eps
            xt.data = _t_fix(tensor(dn), xt.shape)
            var fm = _ag_scalar(func(*ins)).item()
            xt.data = _t_fix(tensor(save), xt.shape)
            var numeric = (fp - fm) / (2.0 * eps)
            var diff = abs(numeric - an_l[j])
            if diff > atol + rtol * abs(numeric):
                ok = false
                bad = "Jacobian mismatch for output 0 with respect to input " + str(leaves[li]) + ",\\nnumerical:" + str(numeric) + "\\nanalytical:" + str(an_l[j])
            j = j + 1
        li = li + 1
    if not ok and raise_exception:
        raise RuntimeError(bad)
    return ok

# ── torch.autograd.functional ───────────────────────────────────────────────
def _af_flat_in(inputs):
    if type(inputs) == "tuple":
        return [list(inputs), true]
    return [[inputs], false]

def _af_leaf(x):
    var t = _t_wrap(x)
    var c = Tensor(list(t.data) if type(t.data) == "list" else t.data, true, t.shape)
    return c

def _af_run(func, ins):
    var prev = _grad_state[0]
    _grad_state[0] = true
    var out = func(*ins)
    _grad_state[0] = prev
    return out

def _af_jacobian(func, inputs, create_graph=false, strict=false, vectorize=false, strategy="reverse-mode"):
    var fi = _af_flat_in(inputs)
    var leaves = [_af_leaf(x) for x in fi[0]]
    var out = _af_run(func, leaves)
    var tup_out = type(out) == "tuple"
    var outs = list(out) if tup_out else [out]
    var rows = []
    var oi = 0
    while oi < len(outs):
        var o = outs[oi]
        var m = _t_numel(o.shape)
        var per_in = []
        var q = 0
        while q < len(leaves):
            per_in.append([])
            q = q + 1
        var r = 0
        while r < m:
            var seed = [0.0] * m
            seed[r] = 1.0
            var sd = _t_fix(tensor(seed), o.shape)
            var gs = _t_backward_core([o], [sd], false, leaves, none)
            q = 0
            while q < len(leaves):
                var g = gs[q]
                if g == none:
                    g = nt_full([_t_numel(leaves[q].shape)], 0.0)
                per_in[q].append(_t_flat(g))
                q = q + 1
            r = r + 1
        var jac_in = []
        q = 0
        while q < len(leaves):
            var flat = []
            var rr = 0
            while rr < m:
                flat = flat + per_in[q][rr]
                rr = rr + 1
            var shp = o.shape + leaves[q].shape
            jac_in.append(Tensor(_t_fix(tensor(flat), shp), false, shp))
            q = q + 1
        rows.append(jac_in)
        oi = oi + 1
    if not tup_out and not fi[1]:
        return rows[0][0]
    if not tup_out:
        return tuple(rows[0])
    if not fi[1]:
        return tuple([r[0] for r in rows])
    return tuple([tuple(r) for r in rows])

def _af_grad_at(func, xs):
    var leaves = [_af_leaf(x) for x in xs]
    var out = _af_run(func, leaves)
    var gs = _t_backward_core([out], [1.0 if len(out.shape) == 0 else nt_full(out.shape, 1.0)], false, leaves, none)
    var res = []
    var q = 0
    while q < len(leaves):
        var g = gs[q]
        if g == none:
            g = nt_full([_t_numel(leaves[q].shape)], 0.0)
        res.append(_t_flat(g))
        q = q + 1
    return res

def _af_shift(xs, which, delta):
    var out = []
    var q = 0
    while q < len(xs):
        var t = _t_wrap(xs[q])
        if q == which[0]:
            var d = list(_t_flat(t.data))
            d[which[1]] = d[which[1]] + delta
            out.append(Tensor(_t_fix(tensor(d), t.shape), false, t.shape))
        else:
            out.append(t)
        q = q + 1
    return out

def _af_hessian(func, inputs, create_graph=false, strict=false, vectorize=false, outer_jacobian_strategy="reverse-mode"):
    var fi = _af_flat_in(inputs)
    var xs = fi[0]
    var n_in = len(xs)
    var blocks = []
    var a = 0
    while a < n_in:
        var row = []
        var b = 0
        while b < n_in:
            row.append(none)
            b = b + 1
        blocks.append(row)
        a = a + 1
    var bi = 0
    while bi < n_in:
        var xb = _t_wrap(xs[bi])
        var nb = _t_numel(xb.shape)
        var cols = []
        var j = 0
        while j < nb:
            var scale = 0.001 * max(1.0, abs(_t_flat(xb.data)[j]))
            var gp1 = _af_grad_at(func, _af_shift(xs, [bi, j], scale))
            var gm1 = _af_grad_at(func, _af_shift(xs, [bi, j], -scale))
            var gp2 = _af_grad_at(func, _af_shift(xs, [bi, j], 2.0 * scale))
            var gm2 = _af_grad_at(func, _af_shift(xs, [bi, j], -2.0 * scale))
            var col = []
            var ai = 0
            while ai < n_in:
                var v = []
                var e = 0
                while e < len(gp1[ai]):
                    v.append((-gp2[ai][e] + 8.0 * gp1[ai][e] - 8.0 * gm1[ai][e] + gm2[ai][e]) / (12.0 * scale))
                    e = e + 1
                col.append(v)
                ai = ai + 1
            cols.append(col)
            j = j + 1
        # blocks[ai][bi] has shape xs[ai].shape + xs[bi].shape
        var ai2 = 0
        while ai2 < n_in:
            var na = _t_numel(_t_wrap(xs[ai2]).shape)
            var flat = []
            var r = 0
            while r < na:
                var c = 0
                while c < nb:
                    flat.append(cols[c][ai2][r])
                    c = c + 1
                r = r + 1
            var shp = _t_wrap(xs[ai2]).shape + xb.shape
            blocks[ai2][bi] = Tensor(_t_fix(tensor(flat), shp), false, shp)
            ai2 = ai2 + 1
        bi = bi + 1
    if not fi[1]:
        return blocks[0][0]
    return tuple([tuple(r) for r in blocks])

def _af_vjp(func, inputs, v=none, create_graph=false, strict=false):
    var fi = _af_flat_in(inputs)
    var leaves = [_af_leaf(x) for x in fi[0]]
    var out = _af_run(func, leaves)
    var seed = none
    if v == none:
        if len(out.shape) == 0:
            seed = 1.0
        else:
            raise RuntimeError("The vector v can only be None if the user-provided function returns a single Tensor with a single element.")
    else:
        seed = _t_wrap(v).data
    var gs = _t_backward_core([out], [seed], false, leaves, none)
    var res = []
    var q = 0
    while q < len(leaves):
        var g = gs[q]
        if g == none:
            g = nt_full([_t_numel(leaves[q].shape)], 0.0) if len(leaves[q].shape) > 0 else 0.0
        res.append(Tensor(list(g) if type(g) == "list" else g, false, leaves[q].shape))
        q = q + 1
    var o = Tensor(out.data, false, out.shape)
    if fi[1]:
        return (o, tuple(res))
    return (o, res[0])

def _af_jvp(func, inputs, v=none, create_graph=false, strict=false):
    var fi = _af_flat_in(inputs)
    var vs = _ag_list(v) if v != none else none
    var J = _af_jacobian(func, inputs)
    var out = func(*[_t_wrap(x) for x in fi[0]])
    var jl = _ag_list(J) if (type(J) == "tuple" or type(J) == "list") else [J]
    var total = none
    var q = 0
    while q < len(fi[0]):
        var vec = _t_reshape(_t_wrap(vs[q]), [-1])
        var Jq = jl[q]
        var m = _t_numel(out.shape)
        var piece = _t_matmul(_t_reshape(Jq, [m, -1]), vec)
        if total == none:
            total = piece
        else:
            total = _t_bin("add", total, piece)
        q = q + 1
    return (Tensor(out.data, false, out.shape), _t_reshape(total, out.shape))

def _af_hvp(func, inputs, v=none, create_graph=false, strict=false):
    var fi = _af_flat_in(inputs)
    var xs = fi[0]
    var vs = _ag_list(v)
    var h = 0.001
    var plus = []
    var minus = []
    var q = 0
    while q < len(xs):
        var t = _t_wrap(xs[q])
        var vv = _t_wrap(vs[q])
        plus.append(Tensor(_t_fix(tensor([a + h * b for a, b in zip(_t_flat(t.data), _t_flat(vv.data))]), t.shape), false, t.shape))
        minus.append(Tensor(_t_fix(tensor([a - h * b for a, b in zip(_t_flat(t.data), _t_flat(vv.data))]), t.shape), false, t.shape))
        q = q + 1
    var gp = _af_grad_at(func, plus)
    var gm = _af_grad_at(func, minus)
    var plus2 = []
    var minus2 = []
    q = 0
    while q < len(xs):
        var t2 = _t_wrap(xs[q])
        var vv2 = _t_wrap(vs[q])
        plus2.append(Tensor(_t_fix(tensor([a + 2.0 * h * b for a, b in zip(_t_flat(t2.data), _t_flat(vv2.data))]), t2.shape), false, t2.shape))
        minus2.append(Tensor(_t_fix(tensor([a - 2.0 * h * b for a, b in zip(_t_flat(t2.data), _t_flat(vv2.data))]), t2.shape), false, t2.shape))
        q = q + 1
    var gp2 = _af_grad_at(func, plus2)
    var gm2 = _af_grad_at(func, minus2)
    var out = func(*[_t_wrap(x) for x in xs])
    var res = []
    q = 0
    while q < len(xs):
        var t3 = _t_wrap(xs[q])
        var d = []
        var e = 0
        while e < len(gp[q]):
            d.append((-gp2[q][e] + 8.0 * gp[q][e] - 8.0 * gm[q][e] + gm2[q][e]) / (12.0 * h))
            e = e + 1
        res.append(Tensor(_t_fix(tensor(d), t3.shape), false, t3.shape))
        q = q + 1
    var o = Tensor(out.data, false, out.shape)
    if fi[1]:
        return (o, tuple(res))
    return (o, res[0])

class _AutogradFunctional:
    def __init__(self):
        self.jacobian = _af_jacobian
        self.hessian = _af_hessian
        self.vjp = _af_vjp
        self.jvp = _af_jvp
        self.hvp = _af_hvp
        self.vhp = _af_hvp

class _AnomalyCtx:
    def __init__(self, mode=true):
        self.mode = mode
    def __enter__(self):
        return self
    def __exit__(self, a=none, b=none, c=none):
        return false

class _AutogradNS:
    def __init__(self):
        self.grad = _ag_grad
        self.backward = _ag_backward
        self.Function = Function
        self.FunctionCtx = FunctionCtx
        self.gradcheck = _ag_gradcheck
        self.functional = _AutogradFunctional()
        self.Variable = Variable
    def no_grad(self):
        return _GradMode(false)
    def enable_grad(self):
        return _GradMode(true)
    def set_grad_enabled(self, mode):
        _grad_state[0] = mode
        return _GradMode(mode)
    def inference_mode(self, mode=true):
        return _GradMode(not mode)
    def is_grad_enabled(self):
        return _grad_state[0]
    def detect_anomaly(self, check_nan=true):
        return _AnomalyCtx(true)
    def set_detect_anomaly(self, mode, check_nan=true):
        return _AnomalyCtx(mode)

var autograd = _AutogradNS()

# ── torch.func / vmap / checkpoint ──────────────────────────────────────────
def _fn_vmap(func, in_dims=0, out_dims=0, randomness="error", chunk_size=none):
    def mapped(*args):
        var dims = in_dims
        if type(dims) == "int" or dims == none:
            dims = [in_dims] * len(args)
        var n = none
        var i = 0
        while i < len(args):
            if dims[i] != none:
                var t = _t_wrap(args[i])
                n = t.shape[_o_dim(dims[i], len(t.shape))]
            i = i + 1
        if n == none:
            raise ValueError("vmap: at least one input must be mapped")
        var outs = []
        var b = 0
        while b < n:
            var cur = []
            i = 0
            while i < len(args):
                if dims[i] == none:
                    cur.append(args[i])
                else:
                    var t2 = _t_wrap(args[i])
                    cur.append(_m_squeeze(_t_index_select(t2, dims[i], [b]), dims[i]))
                i = i + 1
            outs.append(func(*cur))
            b = b + 1
        if isinstance(outs[0], Tensor):
            return _t_stack(outs, out_dims)
        if type(outs[0]) == "tuple" or type(outs[0]) == "list":
            var k = len(outs[0])
            return tuple([_t_stack([o[j] for o in outs], out_dims) for j in range(k)])
        return Tensor(tensor([float(o) for o in outs]), false, [len(outs)])
    return mapped

def _fn_grad(func, argnums=0, has_aux=false):
    def g(*args):
        var an = argnums
        var idxs = [an] if type(an) == "int" else list(an)
        var leaves = []
        var full = []
        var i = 0
        while i < len(args):
            if i in idxs:
                var lf = _af_leaf(args[i])
                leaves.append(lf)
                full.append(lf)
            else:
                full.append(args[i])
            i = i + 1
        var prev = _grad_state[0]
        _grad_state[0] = true
        var out = func(*full)
        _grad_state[0] = prev
        var aux = none
        if has_aux:
            aux = out[1]
            out = out[0]
        var gs = _t_backward_core([out], [1.0 if len(out.shape) == 0 else nt_full(out.shape, 1.0)], false, leaves, none)
        var res = []
        var q = 0
        while q < len(leaves):
            var gg = gs[q]
            if gg == none:
                gg = nt_full([_t_numel(leaves[q].shape)], 0.0) if len(leaves[q].shape) > 0 else 0.0
            res.append(Tensor(list(gg) if type(gg) == "list" else gg, false, leaves[q].shape))
            q = q + 1
        var r = res[0] if type(argnums) == "int" else tuple(res)
        if has_aux:
            return (r, aux)
        return r
    return g

def _fn_grad_and_value(func, argnums=0, has_aux=false):
    def gv(*args):
        var g = _fn_grad(func, argnums, has_aux)(*args)
        var v = func(*args)
        if has_aux:
            return (g[0], (v[0], v[1]))
        return (g, v)
    return gv

def _fn_jacrev(func, argnums=0, has_aux=false):
    def j(*args):
        var an = argnums
        var idx = an if type(an) == "int" else an[0]
        def fn(x):
            var a = list(args)
            a[idx] = x
            return func(*a)
        return _af_jacobian(fn, _t_wrap(args[idx]))
    return j

def _fn_hessian(func, argnums=0):
    def h(*args):
        var idx = argnums if type(argnums) == "int" else argnums[0]
        def fn(x):
            var a = list(args)
            a[idx] = x
            return func(*a)
        return _af_hessian(fn, _t_wrap(args[idx]))
    return h

def _fn_functional_call(module, parameters_and_buffers, args=none, kwargs=none):
    var d = parameters_and_buffers
    var named = module.state_dict()
    var saved = {}
    var ks = list(d.keys())
    var i = 0
    while i < len(ks):
        if named.has_key(ks[i]):
            saved[ks[i]] = [named[ks[i]].data, named[ks[i]].requires_grad]
            var src = _t_wrap(d[ks[i]])
            named[ks[i]].data = src.data
        i = i + 1
    var a = args
    if a == none:
        a = ()
    if not (type(a) == "tuple" or type(a) == "list"):
        a = (a,)
    var out = none
    try:
        out = module(*a)
    finally:
        var sk = list(saved.keys())
        var j = 0
        while j < len(sk):
            named[sk[j]].data = saved[sk[j]][0]
            j = j + 1
    return out

class _FuncNS:
    def __init__(self):
        self.vmap = _fn_vmap
        self.grad = _fn_grad
        self.grad_and_value = _fn_grad_and_value
        self.jacrev = _fn_jacrev
        self.jacfwd = _fn_jacrev
        self.hessian = _fn_hessian
        self.functional_call = _fn_functional_call

var torch_func = _FuncNS()

def checkpoint(function, *args, use_reentrant=none, preserve_rng_state=true, **kwargs):
    # activation checkpointing: run `function` without recording its graph,
    # recompute it (with grad) during backward.  Same gradients, and none of
    # the intermediate activations are kept between forward and backward.
    var prev = _grad_state[0]
    _grad_state[0] = false
    var out = none
    try:
        out = function(*args, **kwargs)
    finally:
        _grad_state[0] = prev
    if not prev:
        return out
    var parents = []
    var i = 0
    while i < len(args):
        if isinstance(args[i], Tensor) and args[i].requires_grad:
            parents.append(args[i])
        i = i + 1
    # parameters used inside `function` are reached through its closure /
    # module; they must receive gradients too, so record them via a graph
    # built at recompute time
    var o = Tensor(out.data, true, out.shape)
    o._prev = parents
    def _bw(g):
        var leaves = []
        var call = []
        var k = 0
        while k < len(args):
            if isinstance(args[k], Tensor):
                var lf = Tensor(args[k].data, args[k].requires_grad, args[k].shape)
                call.append(lf)
                if args[k].requires_grad:
                    leaves.append([k, lf])
            else:
                call.append(args[k])
            k = k + 1
        var gm = _grad_state[0]
        _grad_state[0] = true
        var re = function(*call, **kwargs)
        _grad_state[0] = gm
        if re.requires_grad:
            re.backward(Tensor(g, false, re.shape))
        var q = 0
        while q < len(leaves):
            if leaves[q][1]._g != none:
                args[leaves[q][0]]._acc(leaves[q][1]._g)
            q = q + 1
    o._bw = _bw
    return o

# ── namespaces ──────────────────────────────────────────────────────────────
class _NS:
    def __init__(self, label):
        self._label = label
    def __getattr__(self, name):
        var g = globals()
        if name in g:
            return g[name]
        raise AttributeError("module '" + self._label + "' has no attribute '" + name + "'")

class _NNUtilsNS:
    def __init__(self):
        self.clip_grad_norm_ = clip_grad_norm_
        self.clip_grad_value_ = clip_grad_value_
        self.parameters_to_vector = parameters_to_vector
        self.vector_to_parameters = vector_to_parameters
        self.get_total_norm = get_total_norm

class _NNNS:
    def __init__(self):
        self._label = "torch.nn"
        self.functional = F
        self.init = init_ns
        self.utils = _NNUtilsNS()
        self.Parameter = Parameter
        self.Module = Module
    def __getattr__(self, name):
        var g = globals()
        if name in g:
            return g[name]
        raise AttributeError("module 'torch.nn' has no attribute '" + name + "'")

class _LRNS:
    def __getattr__(self, name):
        var g = globals()
        if name in g:
            return g[name]
        raise AttributeError("module 'torch.optim.lr_scheduler' has no attribute '" + name + "'")

class _OptimNS:
    def __init__(self):
        self.lr_scheduler = _LRNS()
    def __getattr__(self, name):
        var g = globals()
        if name in g:
            return g[name]
        raise AttributeError("module 'torch.optim' has no attribute '" + name + "'")

class _DataNS:
    def __getattr__(self, name):
        var g = globals()
        if name in g:
            return g[name]
        raise AttributeError("module 'torch.utils.data' has no attribute '" + name + "'")

class _UtilsNS:
    def __init__(self):
        self.data = _DataNS()
        self.checkpoint = _CheckpointNS()

class _CheckpointNS:
    def checkpoint(self, function, *args, **kwargs):
        return checkpoint(function, *args, **kwargs)

var nn = _NNNS()
var optim = _OptimNS()

def _api_install():
    _Torch.nn = nn
    _Torch.optim = optim
    _Torch.autograd = autograd
    _Torch.utils = _UtilsNS()
    _Torch.func = torch_func
    _Torch.vmap = _tvmap
    _Torch.float32 = torch_float32
    _Torch.float = torch_float32
    _Torch.float64 = torch_float64
    _Torch.double = torch_float64
    _Torch.float16 = torch_float16
    _Torch.half = torch_float16
    _Torch.bfloat16 = torch_bfloat16
    _Torch.int64 = torch_int64
    _Torch.long = torch_int64
    _Torch.int32 = torch_int32
    _Torch.int = torch_int32
    _Torch.int16 = torch_int16
    _Torch.short = torch_int16
    _Torch.int8 = torch_int8
    _Torch.uint8 = torch_uint8
    _Torch.bool = torch_bool
    _Torch.pi = 3.141592653589793
    _Torch.e = 2.718281828459045
    _Torch.inf = float("inf")
    _Torch.nan = float("nan")
    _Torch.Tensor = Tensor
    _Torch.device = _Device
    _Torch.is_tensor = _api_is_tensor
    _Torch.is_floating_point = _api_is_floating
    _Torch.get_default_dtype = _api_default_dtype
    _Torch.set_default_dtype = _api_noop
    _Torch.set_printoptions = _api_noop
    _Torch.set_num_threads = _api_noop
    _Torch.get_num_threads = _api_threads
    _Torch.use_deterministic_algorithms = _api_noop
    _Torch.is_inference_mode_enabled = _api_false
    _Torch.inference_mode = _api_inference_mode
    _Torch.set_grad_enabled = _api_set_grad
    _Torch.initial_seed = _api_initial_seed
    _Torch.seed = _api_seed
    _Torch.finfo = _api_finfo
    _Torch.iinfo = _api_iinfo
    _Torch.promote_types = _api_promote
    _Torch.result_type = _api_result_type
    _Torch.can_cast = _api_can_cast
    _Torch.cuda = _CudaNS()
    _Torch.backends = _BackendsNS()

def _tvmap(self, func, in_dims=0, out_dims=0, randomness="error", chunk_size=none):
    return _fn_vmap(func, in_dims, out_dims, randomness, chunk_size)

def _api_is_tensor(self, x):
    return isinstance(x, Tensor)

def _api_is_floating(self, x):
    return x._dtype == none

def _api_default_dtype(self):
    return torch_float64

def _api_noop(self, *a, **kw):
    return none

def _api_threads(self):
    return 1

def _api_false(self):
    return false

def _api_inference_mode(self, mode=true):
    return _GradMode(not mode)

def _api_set_grad(self, mode):
    _grad_state[0] = mode
    return _GradMode(mode)

var _api_seed_val = [0]

def _api_initial_seed(self):
    return _api_seed_val[0]

def _api_seed(self):
    return _api_seed_val[0]

class _FInfo:
    def __init__(self, bits, eps, mx, tiny):
        self.bits = bits
        self.eps = eps
        self.max = mx
        self.min = -mx
        self.tiny = tiny
        self.smallest_normal = tiny
        self.resolution = eps * 10

def _api_finfo(self, dtype=none):
    if dtype != none and dtype.tname == "float32":
        return _FInfo(32, 1.1920928955078125e-07, 3.4028234663852886e+38, 1.1754943508222875e-38)
    if dtype != none and dtype.tname == "float16":
        return _FInfo(16, 0.0009765625, 65504.0, 6.103515625e-05)
    return _FInfo(64, 2.220446049250313e-16, 1.7976931348623157e+308, 2.2250738585072014e-308)

class _IInfo:
    def __init__(self, bits, mn, mx):
        self.bits = bits
        self.min = mn
        self.max = mx

def _api_iinfo(self, dtype):
    var b = dtype.bits
    if dtype.tname == "uint8":
        return _IInfo(8, 0, 255)
    return _IInfo(b, -(2 ** (b - 1)), 2 ** (b - 1) - 1)

def _api_promote(self, a, b):
    if a.kind == "float" or b.kind == "float":
        if a.kind != "float":
            return b
        if b.kind != "float":
            return a
        if a.bits >= b.bits:
            return a
        return b
    if a.kind == "int" and b.kind == "int":
        if a.bits >= b.bits:
            return a
        return b
    if a.kind == "bool":
        return b
    return a

def _api_result_type(self, a, b):
    var da = a.dtype if isinstance(a, Tensor) else (torch_float64 if type(a) == "float" else torch_int64)
    var db = b.dtype if isinstance(b, Tensor) else (torch_float64 if type(b) == "float" else torch_int64)
    return _api_promote(none, da, db)

def _api_can_cast(self, from_, to):
    if from_.kind == "float" and to.kind != "float":
        return false
    return true

class _CudaNS:
    def is_available(self):
        return false
    def device_count(self):
        return 0
    def manual_seed(self, s):
        return none
    def manual_seed_all(self, s):
        return none
    def synchronize(self, device=none):
        return none
    def empty_cache(self):
        return none

class _BackendsNS:
    def __init__(self):
        self.cudnn = _CudnnNS()
        self.mps = _CudaNS()

class _CudnnNS:
    def __init__(self):
        self.enabled = false
        self.benchmark = false
        self.deterministic = false

_api_install()
