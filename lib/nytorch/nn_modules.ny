# ─── nytorch nn modules, the rest ────────────────────────────────────────────
# Module's PyTorch-shaped API (modules/named_modules/apply/hooks/buffers/
# register_*/get_submodule/dtype and device conversions) and the layers
# layers.ny / activations.ny / losses.ny lack: transposed convolutions,
# adaptive pooling, instance norm, padding, upsampling, pixel shuffle,
# containers (ModuleDict, ParameterList/Dict), Bilinear, EmbeddingBag,
# Transformer decoder / full Transformer, and the remaining losses.
#
# Forward hooks wrap the instance's `forward` (an instance attribute shadows
# the class method), so a module without hooks pays nothing per call.

import "lib/nytorch/tensor.ny"
import "lib/nytorch/torch_ops.ny"
import "lib/nytorch/linalg.ny"
import "lib/nytorch/module.ny"
import "lib/nytorch/layers.ny"
import "lib/nytorch/activations.ny"
import "lib/nytorch/attention.ny"
import "lib/nytorch/nn_functional.ny"

# ── Module API ──────────────────────────────────────────────────────────────
def _nm_named_modules(self, prefix="", memo=none):
    var seen = memo
    if seen == none:
        seen = {}
    var out = []
    if seen.has_key(id(self)):
        return out
    seen[id(self)] = true
    out.append([prefix, self])
    var ch = self.named_children()
    var i = 0
    while i < len(ch):
        var sub = prefix + "." + ch[i][0] if prefix != "" else ch[i][0]
        out = out + _nm_named_modules(ch[i][1], sub, seen)
        i = i + 1
    return out

def _nm_modules(self):
    return [p[1] for p in _nm_named_modules(self)]

def _nm_apply(self, fn):
    var ch = self.children()
    var i = 0
    while i < len(ch):
        _nm_apply(ch[i], fn)
        i = i + 1
    fn(self)
    return self

def _nm_add_module(self, name, module):
    setattr(self, name, module)

def _nm_register_parameter(self, name, param):
    setattr(self, name, param)

def _nm_get_submodule(self, target):
    if target == "":
        return self
    var m = self
    var parts = target.split(".")
    var i = 0
    while i < len(parts):
        var p = parts[i]
        var found = none
        var ch = m.named_children()
        var j = 0
        while j < len(ch):
            if ch[j][0] == p:
                found = ch[j][1]
            j = j + 1
        if found == none:
            if hasattr(m, "layers") and p.isdigit():
                found = m.layers[int(p)]
            elif hasattr(m, "items") and p.isdigit():
                found = m.items[int(p)]
            else:
                raise AttributeError(m.class_name() + " has no attribute `" + p + "`")
        m = found
        i = i + 1
    return m

def _nm_get_parameter(self, target):
    var np = self.named_parameters()
    var i = 0
    while i < len(np):
        if np[i][0] == target:
            return np[i][1]
        i = i + 1
    raise AttributeError("`" + target + "` is not an nn.Parameter")

def _nm_get_buffer(self, target):
    var nb = self.named_buffers()
    var i = 0
    while i < len(nb):
        if nb[i][0] == target:
            return nb[i][1]
        i = i + 1
    raise AttributeError("`" + target + "` is not a buffer")

def _nm_buffers(self):
    return [p[1] for p in self.named_buffers()]

def _nm_train(self, mode=true):
    return self.train_mode(mode)

def _nm_requires_grad(self, requires_grad=true):
    var ps = self.parameters()
    var i = 0
    while i < len(ps):
        ps[i].requires_grad = requires_grad
        i = i + 1
    return self

def _nm_zero_grad(self, set_to_none=true):
    var ps = self.parameters()
    var i = 0
    while i < len(ps):
        if set_to_none or ps[i]._g == none:
            ps[i]._g = none
        elif type(ps[i]._g) == "list":
            ps[i]._g = nt_full([len(ps[i]._g)], 0.0)
        else:
            ps[i]._g = 0.0
        i = i + 1

def _nm_self(self, *a, **kw):
    return self

# forward / forward-pre hooks, by wrapping the instance's forward
class _RemovableHandle:
    def __init__(self, module, kind, hook):
        self.module = module
        self.kind = kind
        self.hook = hook
    def remove(self):
        var lst = getattr(self.module, self.kind)
        var i = 0
        while i < len(lst):
            if lst[i] == self.hook:
                lst.pop(i)
                break
            i = i + 1
        _nm_rewrap(self.module)

def _nm_rewrap(m):
    var pre = m._pre_hooks
    var post = m._fwd_hooks
    var bw = m._bw_hooks
    if (pre == none or len(pre) == 0) and (post == none or len(post) == 0) and (bw == none or len(bw) == 0):
        if m._orig_forward != none:
            delattr(m, "forward")
            m._orig_forward = none
        return
    if m._orig_forward == none:
        m._orig_forward = m.forward
    var orig = m._orig_forward
    def wrapped(*args, **kw):
        var a = args
        var ph = m._pre_hooks
        if ph != none:
            var i = 0
            while i < len(ph):
                var r = ph[i](m, a)
                if r != none:
                    if type(r) == "tuple" or type(r) == "list":
                        a = tuple(r)
                    else:
                        a = (r,)
                i = i + 1
        var bh = m._bw_hooks
        if bh != none and len(bh) > 0:
            a = _nm_bw_in(m, a)
        var out = orig(*a, **kw)
        if bh != none and len(bh) > 0:
            out = _nm_bw_out(m, out)
        var fh = m._fwd_hooks
        if fh != none:
            var k = 0
            while k < len(fh):
                var r2 = fh[k](m, a, out)
                if r2 != none:
                    out = r2
                k = k + 1
        return out
    m.forward = wrapped

# full backward hooks: identity nodes around the inputs and the output
def _nm_ident(t, record):
    var o = Tensor(t.data, false, t.shape)
    if _grad_state[0] and t.requires_grad:
        o.requires_grad = true
        o._prev = [t]
        def _bw(g):
            var r = record(g)
            t._acc(r)
        o._bw = _bw
    return o

def _nm_bw_in(m, args):
    var st = {"gin": [], "gout": none, "n": 0}
    m._bw_state = st
    var out = []
    var i = 0
    while i < len(args):
        var a = args[i]
        if isinstance(a, Tensor) and a.requires_grad:
            st["n"] = st["n"] + 1
            var idx = i
            def rec(g, idx=idx, shape=a.shape):
                return _nm_bw_fire(m, idx, g, shape)
            out.append(_nm_ident(a, rec))
        else:
            out.append(a)
        i = i + 1
    return tuple(out)

def _nm_bw_fire(m, idx, g, shape):
    var st = m._bw_state
    var gi = Tensor(g, false, shape)
    var hooks = m._bw_hooks
    var res = g
    var k = 0
    while k < len(hooks):
        var r = hooks[k](m, (gi,), (Tensor(st["gout"], false, st["gout_shape"]) if st["gout"] != none else none,))
        if r != none:
            var rr = r
            if type(r) == "tuple" or type(r) == "list":
                rr = r[0]
            res = _t_wrap(rr).data
            gi = Tensor(res, false, shape)
        k = k + 1
    return res

def _nm_bw_out(m, out):
    if not isinstance(out, Tensor) or not out.requires_grad:
        return out
    def rec(g):
        var st = m._bw_state
        st["gout"] = g
        st["gout_shape"] = out.shape
        return g
    return _nm_ident(out, rec)

def _nm_register_forward_hook(self, hook):
    if self._fwd_hooks == none:
        self._fwd_hooks = []
    self._fwd_hooks.append(hook)
    _nm_rewrap(self)
    return _RemovableHandle(self, "_fwd_hooks", hook)

def _nm_register_forward_pre_hook(self, hook):
    if self._pre_hooks == none:
        self._pre_hooks = []
    self._pre_hooks.append(hook)
    _nm_rewrap(self)
    return _RemovableHandle(self, "_pre_hooks", hook)

def _nm_register_full_backward_hook(self, hook):
    if self._bw_hooks == none:
        self._bw_hooks = []
    self._bw_hooks.append(hook)
    _nm_rewrap(self)
    return _RemovableHandle(self, "_bw_hooks", hook)

def _nm_cast(self, dtype=none, *a, **kw):
    return self

def _nm_state_dict(self):
    # a copy-free dict of the live tensors, in PyTorch's order (parameters
    # of a module before those of its children is the sorted order here)
    var sd = {}
    var np = self.named_parameters()
    var i = 0
    while i < len(np):
        sd[np[i][0]] = np[i][1]
        i = i + 1
    var nb = self.named_buffers()
    i = 0
    while i < len(nb):
        sd[nb[i][0]] = nb[i][1]
        i = i + 1
    return sd

def _nm_load_state_dict(self, sd, strict=true, assign=false):
    var own = self.state_dict()
    var missing = []
    var unexpected = []
    var keys = sorted(own.keys())
    var i = 0
    while i < len(keys):
        var k = keys[i]
        if not sd.has_key(k):
            missing.append(k)
        else:
            var dst = own[k]
            var src = _t_wrap(sd[k])
            if src.shape != dst.shape:
                raise RuntimeError("Error(s) in loading state_dict: size mismatch for " + k + ": copying a param with shape " + str(src.shape) + " from checkpoint, the shape in current model is " + str(dst.shape) + ".")
            if type(dst.data) == "list":
                nt_copy_(dst.data, src.data)
            else:
                dst.data = src.data
        i = i + 1
    var sk = list(sd.keys())
    i = 0
    while i < len(sk):
        if not own.has_key(sk[i]):
            unexpected.append(sk[i])
        i = i + 1
    if strict and (len(missing) > 0 or len(unexpected) > 0):
        var msg = "Error(s) in loading state_dict for " + self.class_name() + ":"
        if len(missing) > 0:
            msg = msg + " Missing key(s) in state_dict: " + ", ".join(["\"" + m + "\"" for m in missing]) + "."
        if len(unexpected) > 0:
            msg = msg + " Unexpected key(s) in state_dict: " + ", ".join(["\"" + m + "\"" for m in unexpected]) + "."
        raise KeyError(msg)
    return _NamedTuple2(missing, unexpected, "missing_keys", "unexpected_keys")

def _nm_install():
    Module._fwd_hooks = none
    Module._pre_hooks = none
    Module._bw_hooks = none
    Module._orig_forward = none
    Module._bw_state = none
    Module.named_modules = _nm_named_modules
    Module.modules = _nm_modules
    Module.apply = _nm_apply
    Module.add_module = _nm_add_module
    Module.register_module = _nm_add_module
    Module.register_parameter = _nm_register_parameter
    Module.get_submodule = _nm_get_submodule
    Module.get_parameter = _nm_get_parameter
    Module.get_buffer = _nm_get_buffer
    Module.buffers = _nm_buffers
    Module.train = _nm_train
    Module.requires_grad_ = _nm_requires_grad
    Module.zero_grad = _nm_zero_grad
    Module.cpu = _nm_self
    Module.cuda = _nm_self
    Module.float = _nm_self
    Module.double = _nm_self
    Module.half = _nm_self
    Module.bfloat16 = _nm_self
    Module.to = _nm_self
    Module.type = _nm_self
    Module.share_memory = _nm_self
    Module.register_forward_hook = _nm_register_forward_hook
    Module.register_forward_pre_hook = _nm_register_forward_pre_hook
    Module.register_full_backward_hook = _nm_register_full_backward_hook
    Module.load_state_dict = _nm_load_state_dict

# ── containers ──────────────────────────────────────────────────────────────
class ModuleDict(Module):
    def __init__(self, modules=none):
        super().__init__()
        self._d = {}
        self._order = []
        if modules != none:
            self.update(modules)
    def update(self, modules):
        var ks = list(modules.keys())
        var i = 0
        while i < len(ks):
            self[ks[i]] = modules[ks[i]]
            i = i + 1
    def __setitem__(self, key, module):
        if not self._d.has_key(key):
            self._order.append(key)
        self._d[key] = module
        setattr(self, "m_" + str(key), module)
    def __getitem__(self, key):
        return self._d[key]
    def __len__(self):
        return len(self._order)
    def __contains__(self, key):
        return self._d.has_key(key)
    def keys(self):
        return list(self._order)
    def values(self):
        return [self._d[k] for k in self._order]
    def items(self):
        return [(k, self._d[k]) for k in self._order]
    def forward(self, x):
        raise NotImplementedError("ModuleDict has no forward()")

class ParameterList(Module):
    def __init__(self, values=none):
        super().__init__()
        self.items_ = []
        if values != none:
            var i = 0
            while i < len(values):
                self.append(values[i])
                i = i + 1
    def append(self, p):
        var q = p
        if not is_parameter(q):
            q = Parameter(_t_wrap(p))
        self.items_.append(q)
        return self
    def extend(self, ps):
        var i = 0
        while i < len(ps):
            self.append(ps[i])
            i = i + 1
        return self
    def __getitem__(self, i):
        return self.items_[i]
    def __setitem__(self, i, p):
        self.items_[i] = p if is_parameter(p) else Parameter(_t_wrap(p))
    def __len__(self):
        return len(self.items_)
    def __iter__(self):
        return iter(self.items_)
    def forward(self, x):
        raise NotImplementedError("ParameterList has no forward()")

class ParameterDict(Module):
    def __init__(self, parameters=none):
        super().__init__()
        self._d = {}
        self._order = []
        if parameters != none:
            var ks = list(parameters.keys())
            var i = 0
            while i < len(ks):
                self[ks[i]] = parameters[ks[i]]
                i = i + 1
    def __setitem__(self, key, p):
        var q = p
        if not is_parameter(q):
            q = Parameter(_t_wrap(p))
        if not self._d.has_key(key):
            self._order.append(key)
        self._d[key] = q
        setattr(self, "p_" + str(key), q)
    def __getitem__(self, key):
        return self._d[key]
    def __len__(self):
        return len(self._order)
    def __contains__(self, key):
        return self._d.has_key(key)
    def keys(self):
        return list(self._order)
    def values(self):
        return [self._d[k] for k in self._order]
    def items(self):
        return [(k, self._d[k]) for k in self._order]
    def forward(self, x):
        raise NotImplementedError("ParameterDict has no forward()")

# ── activations ─────────────────────────────────────────────────────────────
class ReLU6(Module):
    def forward(self, x):
        return _fx_relu6(x)

class SELU(Module):
    def forward(self, x):
        return _fx_selu(x)

class Hardtanh(Module):
    def __init__(self, min_val=-1.0, max_val=1.0):
        super().__init__()
        self.min_val = min_val
        self.max_val = max_val
    def forward(self, x):
        return _fx_hardtanh(x, self.min_val, self.max_val)

class LogSigmoid(Module):
    def forward(self, x):
        return _fx_logsigmoid(x)

class Tanhshrink(Module):
    def forward(self, x):
        return _fx_tanhshrink(x)

class Softmin(Module):
    def __init__(self, dim=-1):
        super().__init__()
        self.dim = dim
    def forward(self, x):
        return _fx_softmin(x, self.dim)

class Softmax2d(Module):
    def forward(self, x):
        return _t_softmax(_t_wrap(x), -3, false)

class RReLU(Module):
    def __init__(self, lower=0.125, upper=0.3333333333333333):
        super().__init__()
        self.lower = lower
        self.upper = upper
    def forward(self, x):
        return _fx_rrelu(x, self.lower, self.upper, self.training)

# ── convolution / pooling ───────────────────────────────────────────────────
class ConvTranspose2d(Module):
    def __init__(self, in_channels, out_channels, kernel_size, stride=1, padding=0, output_padding=0, groups=1, bias=true, dilation=1):
        super().__init__()
        var k = _fx_pair(kernel_size)
        self.in_channels = in_channels
        self.out_channels = out_channels
        self.kernel_size = k
        self.stride = _fx_pair(stride)
        self.padding = _fx_pair(padding)
        self.output_padding = _fx_pair(output_padding)
        self.dilation = _fx_pair(dilation)
        self.groups = groups
        var fan_in = (out_channels // groups) * k[0] * k[1]
        var bound = 1.0 / sqrt(1.0 * fan_in)
        self.weight = _l_uniform([in_channels, out_channels // groups, k[0], k[1]], bound)
        self.bias = none
        if bias:
            self.bias = _l_uniform([out_channels], bound)
    def forward(self, x):
        return _fx_conv_transpose2d(x, self.weight, self.bias, self.stride, self.padding, self.output_padding, self.groups, self.dilation)

class ConvTranspose1d(Module):
    def __init__(self, in_channels, out_channels, kernel_size, stride=1, padding=0, output_padding=0, groups=1, bias=true, dilation=1):
        super().__init__()
        var k = kernel_size
        self.in_channels = in_channels
        self.out_channels = out_channels
        self.kernel_size = k
        self.stride = stride
        self.padding = padding
        self.output_padding = output_padding
        self.dilation = dilation
        self.groups = groups
        var bound = 1.0 / sqrt(1.0 * ((out_channels // groups) * k))
        self.weight = _l_uniform([in_channels, out_channels // groups, k], bound)
        self.bias = none
        if bias:
            self.bias = _l_uniform([out_channels], bound)
    def forward(self, x):
        return _fx_conv_transpose1d(x, self.weight, self.bias, self.stride, self.padding, self.output_padding, self.groups, self.dilation)

class AdaptiveAvgPool2d(Module):
    def __init__(self, output_size):
        super().__init__()
        self.output_size = output_size
    def forward(self, x):
        return _fx_adaptive_avg_pool2d(x, self.output_size)

class AdaptiveAvgPool1d(Module):
    def __init__(self, output_size):
        super().__init__()
        self.output_size = output_size
    def forward(self, x):
        return _fx_adaptive_avg_pool1d(x, self.output_size)

class AdaptiveMaxPool2d(Module):
    def __init__(self, output_size):
        super().__init__()
        self.output_size = output_size
    def forward(self, x):
        return _fx_adaptive_max_pool2d(x, self.output_size)

class AdaptiveMaxPool1d(Module):
    def __init__(self, output_size):
        super().__init__()
        self.output_size = output_size
    def forward(self, x):
        return _fx_adaptive_max_pool1d(x, self.output_size)

class InstanceNorm1d(Module):
    def __init__(self, num_features, eps=0.00001, momentum=0.1, affine=false, track_running_stats=false):
        super().__init__()
        self.num_features = num_features
        self.eps = eps
        self.weight = none
        self.bias = none
        if affine:
            self.weight = _l_const([num_features], 1.0)
            self.bias = _l_const([num_features], 0.0)
    def forward(self, x):
        var t = _t_wrap(x)
        if len(t.shape) == 2:
            return _m_squeeze(_fx_instance_norm(_m_unsqueeze(t, 0), none, none, self.weight, self.bias, true, 0.1, self.eps), 0)
        return _fx_instance_norm(t, none, none, self.weight, self.bias, true, 0.1, self.eps)

class InstanceNorm2d(Module):
    def __init__(self, num_features, eps=0.00001, momentum=0.1, affine=false, track_running_stats=false):
        super().__init__()
        self.num_features = num_features
        self.eps = eps
        self.weight = none
        self.bias = none
        if affine:
            self.weight = _l_const([num_features], 1.0)
            self.bias = _l_const([num_features], 0.0)
    def forward(self, x):
        var t = _t_wrap(x)
        if len(t.shape) == 3:
            return _m_squeeze(_fx_instance_norm(_m_unsqueeze(t, 0), none, none, self.weight, self.bias, true, 0.1, self.eps), 0)
        return _fx_instance_norm(t, none, none, self.weight, self.bias, true, 0.1, self.eps)

class LocalResponseNorm(Module):
    def __init__(self, size, alpha=0.0001, beta=0.75, k=1.0):
        super().__init__()
        self.size = size
        self.alpha = alpha
        self.beta = beta
        self.k = k
    def forward(self, x):
        return _fx_local_response_norm(x, self.size, self.alpha, self.beta, self.k)

class Dropout1d(Module):
    def __init__(self, p=0.5):
        super().__init__()
        self.p = p
    def forward(self, x):
        return _fx_dropout1d(x, self.p, self.training)

class Dropout2d(Module):
    def __init__(self, p=0.5):
        super().__init__()
        self.p = p
    def forward(self, x):
        return _fx_dropout2d(x, self.p, self.training)

class Dropout3d(Module):
    def __init__(self, p=0.5):
        super().__init__()
        self.p = p
    def forward(self, x):
        return _fx_dropout3d(x, self.p, self.training)

class AlphaDropout(Module):
    def __init__(self, p=0.5):
        super().__init__()
        self.p = p
    def forward(self, x):
        return _fx_alpha_dropout(x, self.p, self.training)

# ── padding / resampling ────────────────────────────────────────────────────
class _PadND(Module):
    def _setup(self, padding, nd, mode, value):
        var p = padding
        if type(p) == "int":
            p = [p] * (2 * nd)
        self.padding = list(p)
        self.mode = mode
        self.value = value
    def forward(self, x):
        return _fx_pad(x, self.padding, self.mode, self.value)

class ZeroPad1d(_PadND):
    def __init__(self, padding):
        super().__init__()
        self._setup(padding, 1, "constant", 0.0)

class ZeroPad2d(_PadND):
    def __init__(self, padding):
        super().__init__()
        self._setup(padding, 2, "constant", 0.0)

class ConstantPad1d(_PadND):
    def __init__(self, padding, value):
        super().__init__()
        self._setup(padding, 1, "constant", value)

class ConstantPad2d(_PadND):
    def __init__(self, padding, value):
        super().__init__()
        self._setup(padding, 2, "constant", value)

class ReflectionPad1d(_PadND):
    def __init__(self, padding):
        super().__init__()
        self._setup(padding, 1, "reflect", 0.0)

class ReflectionPad2d(_PadND):
    def __init__(self, padding):
        super().__init__()
        self._setup(padding, 2, "reflect", 0.0)

class ReplicationPad1d(_PadND):
    def __init__(self, padding):
        super().__init__()
        self._setup(padding, 1, "replicate", 0.0)

class ReplicationPad2d(_PadND):
    def __init__(self, padding):
        super().__init__()
        self._setup(padding, 2, "replicate", 0.0)

class CircularPad1d(_PadND):
    def __init__(self, padding):
        super().__init__()
        self._setup(padding, 1, "circular", 0.0)

class CircularPad2d(_PadND):
    def __init__(self, padding):
        super().__init__()
        self._setup(padding, 2, "circular", 0.0)

class Upsample(Module):
    def __init__(self, size=none, scale_factor=none, mode="nearest", align_corners=none):
        super().__init__()
        self.size = size
        self.scale_factor = scale_factor
        self.mode = mode
        self.align_corners = align_corners
    def forward(self, x):
        return _fx_interpolate(x, self.size, self.scale_factor, self.mode, self.align_corners)

class UpsamplingNearest2d(Module):
    def __init__(self, size=none, scale_factor=none):
        super().__init__()
        self.size = size
        self.scale_factor = scale_factor
    def forward(self, x):
        return _fx_interpolate(x, self.size, self.scale_factor, "nearest", none)

class UpsamplingBilinear2d(Module):
    def __init__(self, size=none, scale_factor=none):
        super().__init__()
        self.size = size
        self.scale_factor = scale_factor
    def forward(self, x):
        return _fx_interpolate(x, self.size, self.scale_factor, "bilinear", true)

class PixelShuffle(Module):
    def __init__(self, upscale_factor):
        super().__init__()
        self.upscale_factor = upscale_factor
    def forward(self, x):
        return _fx_pixel_shuffle(x, self.upscale_factor)

class PixelUnshuffle(Module):
    def __init__(self, downscale_factor):
        super().__init__()
        self.downscale_factor = downscale_factor
    def forward(self, x):
        return _fx_pixel_unshuffle(x, self.downscale_factor)

class ChannelShuffle(Module):
    def __init__(self, groups):
        super().__init__()
        self.groups = groups
    def forward(self, x):
        return _fx_channel_shuffle(x, self.groups)

class Unfold(Module):
    def __init__(self, kernel_size, dilation=1, padding=0, stride=1):
        super().__init__()
        self.kernel_size = kernel_size
        self.dilation = dilation
        self.padding = padding
        self.stride = stride
    def forward(self, x):
        return _fx_unfold(x, self.kernel_size, self.dilation, self.padding, self.stride)

class Fold(Module):
    def __init__(self, output_size, kernel_size, dilation=1, padding=0, stride=1):
        super().__init__()
        self.output_size = output_size
        self.kernel_size = kernel_size
        self.dilation = dilation
        self.padding = padding
        self.stride = stride
    def forward(self, x):
        return _fx_fold(x, self.output_size, self.kernel_size, self.dilation, self.padding, self.stride)

# ── linear-ish ──────────────────────────────────────────────────────────────
class Bilinear(Module):
    def __init__(self, in1_features, in2_features, out_features, bias=true):
        super().__init__()
        var bound = 1.0 / sqrt(1.0 * in1_features)
        self.in1_features = in1_features
        self.in2_features = in2_features
        self.out_features = out_features
        self.weight = _l_uniform([out_features, in1_features, in2_features], bound)
        self.bias = none
        if bias:
            self.bias = _l_uniform([out_features], bound)
    def __call__(self, x1, x2):
        return _fx_bilinear(x1, x2, self.weight, self.bias)
    def forward(self, x1, x2):
        return _fx_bilinear(x1, x2, self.weight, self.bias)

class EmbeddingBag(Module):
    def __init__(self, num_embeddings, embedding_dim, mode="mean", padding_idx=none):
        super().__init__()
        self.num_embeddings = num_embeddings
        self.embedding_dim = embedding_dim
        self.mode = mode
        self.weight = Parameter(Tensor(nt_randn([num_embeddings, embedding_dim]), false, [num_embeddings, embedding_dim]))
    def __call__(self, input, offsets=none, per_sample_weights=none):
        return _fx_embedding_bag(input, self.weight, offsets, self.mode, per_sample_weights)
    def forward(self, input, offsets=none, per_sample_weights=none):
        return _fx_embedding_bag(input, self.weight, offsets, self.mode, per_sample_weights)

class CosineSimilarity(Module):
    def __init__(self, dim=1, eps=0.00000001):
        super().__init__()
        self.dim = dim
        self.eps = eps
    def __call__(self, x1, x2):
        return _fx_cosine_similarity(x1, x2, self.dim, self.eps)
    def forward(self, x1, x2):
        return _fx_cosine_similarity(x1, x2, self.dim, self.eps)

class PairwiseDistance(Module):
    def __init__(self, p=2.0, eps=0.000001, keepdim=false):
        super().__init__()
        self.p = p
        self.eps = eps
        self.keepdim = keepdim
    def __call__(self, x1, x2):
        return _fx_pairwise_distance(x1, x2, self.p, self.eps, self.keepdim)
    def forward(self, x1, x2):
        return _fx_pairwise_distance(x1, x2, self.p, self.eps, self.keepdim)

# ── losses ──────────────────────────────────────────────────────────────────
class MarginRankingLoss(Module):
    def __init__(self, margin=0.0, reduction="mean"):
        super().__init__()
        self.margin = margin
        self.reduction = reduction
    def __call__(self, x1, x2, y):
        return _fx_margin_ranking_loss(x1, x2, y, self.margin, self.reduction)
    def forward(self, x1, x2, y):
        return _fx_margin_ranking_loss(x1, x2, y, self.margin, self.reduction)

class HingeEmbeddingLoss(Module):
    def __init__(self, margin=1.0, reduction="mean"):
        super().__init__()
        self.margin = margin
        self.reduction = reduction
    def __call__(self, x, y):
        return _fx_hinge_embedding_loss(x, y, self.margin, self.reduction)
    def forward(self, x, y):
        return _fx_hinge_embedding_loss(x, y, self.margin, self.reduction)

class SoftMarginLoss(Module):
    def __init__(self, reduction="mean"):
        super().__init__()
        self.reduction = reduction
    def __call__(self, x, y):
        return _fx_soft_margin_loss(x, y, self.reduction)
    def forward(self, x, y):
        return _fx_soft_margin_loss(x, y, self.reduction)

class PoissonNLLLoss(Module):
    def __init__(self, log_input=true, full=false, eps=0.00000001, reduction="mean"):
        super().__init__()
        self.log_input = log_input
        self.full = full
        self.eps = eps
        self.reduction = reduction
    def __call__(self, x, y):
        return _fx_poisson_nll_loss(x, y, self.log_input, self.full, self.eps, self.reduction)
    def forward(self, x, y):
        return _fx_poisson_nll_loss(x, y, self.log_input, self.full, self.eps, self.reduction)

class GaussianNLLLoss(Module):
    def __init__(self, full=false, eps=0.000001, reduction="mean"):
        super().__init__()
        self.full = full
        self.eps = eps
        self.reduction = reduction
    def __call__(self, x, y, v):
        return _fx_gaussian_nll_loss(x, y, v, self.full, self.eps, self.reduction)
    def forward(self, x, y, v):
        return _fx_gaussian_nll_loss(x, y, v, self.full, self.eps, self.reduction)

class MultiLabelSoftMarginLoss(Module):
    def __init__(self, weight=none, reduction="mean"):
        super().__init__()
        self.weight = weight
        self.reduction = reduction
    def __call__(self, x, y):
        return _fx_multilabel_soft_margin_loss(x, y, self.weight, self.reduction)
    def forward(self, x, y):
        return _fx_multilabel_soft_margin_loss(x, y, self.weight, self.reduction)

class MultiMarginLoss(Module):
    def __init__(self, p=1, margin=1.0, weight=none, reduction="mean"):
        super().__init__()
        self.p = p
        self.margin = margin
        self.weight = weight
        self.reduction = reduction
    def __call__(self, x, y):
        return _fx_multi_margin_loss(x, y, self.p, self.margin, self.weight, self.reduction)
    def forward(self, x, y):
        return _fx_multi_margin_loss(x, y, self.p, self.margin, self.weight, self.reduction)

# ── transformer decoder and the full model ──────────────────────────────────
class TransformerDecoderLayer(Module):
    def __init__(self, d_model, nhead, dim_feedforward=2048, dropout=0.1, activation="relu", batch_first=false, norm_first=false):
        super().__init__()
        self.d_model = d_model
        self.activation = activation
        self.norm_first = norm_first
        self.self_attn = MultiheadAttention(d_model, nhead, dropout, true, batch_first)
        self.multihead_attn = MultiheadAttention(d_model, nhead, dropout, true, batch_first)
        self.linear1 = Linear(d_model, dim_feedforward)
        self.linear2 = Linear(dim_feedforward, d_model)
        self.norm1 = LayerNorm(d_model)
        self.norm2 = LayerNorm(d_model)
        self.norm3 = LayerNorm(d_model)
        self.dropout = Dropout(dropout)
        self.dropout1 = Dropout(dropout)
        self.dropout2 = Dropout(dropout)
        self.dropout3 = Dropout(dropout)
    def __call__(self, tgt, memory, tgt_mask=none, memory_mask=none, tgt_key_padding_mask=none, memory_key_padding_mask=none, tgt_is_causal=false, memory_is_causal=false):
        return self.forward(tgt, memory, tgt_mask, memory_mask, tgt_key_padding_mask, memory_key_padding_mask)
    def _sa(self, x, mask, kpm):
        return self.dropout1.forward(self.self_attn.forward(x, x, x, mask, kpm)[0])
    def _mha(self, x, mem, mask, kpm):
        return self.dropout2.forward(self.multihead_attn.forward(x, mem, mem, mask, kpm)[0])
    def _ff(self, x):
        var h = self.linear1.forward(x)
        if self.activation == "gelu":
            h = h.gelu()
        else:
            h = h.relu()
        return self.dropout3.forward(self.linear2.forward(self.dropout.forward(h)))
    def forward(self, tgt, memory, tgt_mask=none, memory_mask=none, tgt_key_padding_mask=none, memory_key_padding_mask=none, tgt_is_causal=false, memory_is_causal=false):
        var x = _t_wrap(tgt)
        var mem = _t_wrap(memory)
        if self.norm_first:
            x = x + self._sa(self.norm1.forward(x), tgt_mask, tgt_key_padding_mask)
            x = x + self._mha(self.norm2.forward(x), mem, memory_mask, memory_key_padding_mask)
            x = x + self._ff(self.norm3.forward(x))
        else:
            x = self.norm1.forward(x + self._sa(x, tgt_mask, tgt_key_padding_mask))
            x = self.norm2.forward(x + self._mha(x, mem, memory_mask, memory_key_padding_mask))
            x = self.norm3.forward(x + self._ff(x))
        return x

class TransformerDecoder(Module):
    def __init__(self, decoder_layer, num_layers, norm=none):
        super().__init__()
        self.layers = []
        var i = 0
        while i < num_layers:
            self.layers.append(_nm_clone_module(decoder_layer))
            i = i + 1
        self.norm = norm
    def __call__(self, tgt, memory, tgt_mask=none, memory_mask=none, tgt_key_padding_mask=none, memory_key_padding_mask=none, tgt_is_causal=false, memory_is_causal=false):
        return self.forward(tgt, memory, tgt_mask, memory_mask, tgt_key_padding_mask, memory_key_padding_mask)
    def forward(self, tgt, memory, tgt_mask=none, memory_mask=none, tgt_key_padding_mask=none, memory_key_padding_mask=none, tgt_is_causal=false, memory_is_causal=false):
        var x = tgt
        var i = 0
        while i < len(self.layers):
            x = self.layers[i].forward(x, memory, tgt_mask, memory_mask, tgt_key_padding_mask, memory_key_padding_mask)
            i = i + 1
        if self.norm != none:
            x = self.norm.forward(x)
        return x

class _TransformerEncoderStack(Module):
    def __init__(self, encoder_layer, num_layers, norm=none):
        super().__init__()
        self.layers = []
        var i = 0
        while i < num_layers:
            self.layers.append(_nm_clone_module(encoder_layer))
            i = i + 1
        self.norm = norm
    def __call__(self, src, mask=none, src_key_padding_mask=none, is_causal=false):
        return self.forward(src, mask, src_key_padding_mask)
    def forward(self, src, mask=none, src_key_padding_mask=none, is_causal=false):
        var x = src
        var i = 0
        while i < len(self.layers):
            x = self.layers[i].forward(x, mask, src_key_padding_mask)
            i = i + 1
        if self.norm != none:
            x = self.norm.forward(x)
        return x

# an independent copy of a module's parameters (what copy.deepcopy gives)
def _nm_clone_module(m):
    var c = _nm_deepcopy(m)
    return c

def _nm_deepcopy(m):
    var cls = type(m)
    var c = object.__new__(cls)
    var names = m.fields()
    var i = 0
    while i < len(names):
        var nm = names[i]
        setattr(c, nm, _nm_copy_val(getattr(m, nm)))
        i = i + 1
    return c

def _nm_copy_val(v):
    if isinstance(v, Module):
        return _nm_deepcopy(v)
    if isinstance(v, Tensor):
        var d = v.data
        if type(d) == "list":
            d = list(d)
        var t = Tensor(d, v.requires_grad, v.shape)
        if hasattr(v, "_param"):
            t._param = true
        return t
    if type(v) == "list":
        return [_nm_copy_val(e) for e in v]
    if type(v) == "map":
        var o = {}
        var ks = list(v.keys())
        var k = 0
        while k < len(ks):
            o[ks[k]] = _nm_copy_val(v[ks[k]])
            k = k + 1
        return o
    return v

class Transformer(Module):
    def __init__(self, d_model=512, nhead=8, num_encoder_layers=6, num_decoder_layers=6, dim_feedforward=2048, dropout=0.1, activation="relu", batch_first=false, norm_first=false):
        super().__init__()
        self.d_model = d_model
        self.nhead = nhead
        self.batch_first = batch_first
        var el = TransformerEncoderLayer(d_model, nhead, dim_feedforward, dropout, activation, batch_first, norm_first)
        self.encoder = _TransformerEncoderStack(el, num_encoder_layers, LayerNorm(d_model))
        var dl = TransformerDecoderLayer(d_model, nhead, dim_feedforward, dropout, activation, batch_first, norm_first)
        self.decoder = TransformerDecoder(dl, num_decoder_layers, LayerNorm(d_model))
    def __call__(self, src, tgt, src_mask=none, tgt_mask=none, memory_mask=none, src_key_padding_mask=none, tgt_key_padding_mask=none, memory_key_padding_mask=none):
        return self.forward(src, tgt, src_mask, tgt_mask, memory_mask, src_key_padding_mask, tgt_key_padding_mask, memory_key_padding_mask)
    def forward(self, src, tgt, src_mask=none, tgt_mask=none, memory_mask=none, src_key_padding_mask=none, tgt_key_padding_mask=none, memory_key_padding_mask=none):
        var memory = self.encoder.forward(src, src_mask, src_key_padding_mask)
        return self.decoder.forward(tgt, memory, tgt_mask, memory_mask, tgt_key_padding_mask, memory_key_padding_mask)
    def generate_square_subsequent_mask(self, sz):
        return causal_mask(sz)

_nm_install()

# ── 3-d layers ──────────────────────────────────────────────────────────────
class Conv3d(Module):
    def __init__(self, in_channels, out_channels, kernel_size, stride=1, padding=0, dilation=1, groups=1, bias=true):
        super().__init__()
        var k = _fx_triple(kernel_size)
        self.in_channels = in_channels
        self.out_channels = out_channels
        self.kernel_size = k
        self.stride = _fx_triple(stride)
        self.padding = _fx_triple(padding)
        self.dilation = _fx_triple(dilation)
        self.groups = groups
        var fan_in = (in_channels // groups) * k[0] * k[1] * k[2]
        var bound = 1.0 / sqrt(1.0 * fan_in)
        self.weight = _l_uniform([out_channels, in_channels // groups, k[0], k[1], k[2]], bound)
        self.bias = none
        if bias:
            self.bias = _l_uniform([out_channels], bound)
    def forward(self, x):
        return _fx_conv3d(x, self.weight, self.bias, self.stride, self.padding, self.dilation, self.groups)

class MaxPool3d(Module):
    def __init__(self, kernel_size, stride=none, padding=0):
        super().__init__()
        self.kernel_size = kernel_size
        self.stride = stride
        self.padding = padding
    def forward(self, x):
        return _fx_max_pool3d(x, self.kernel_size, self.stride, self.padding)

class AvgPool3d(Module):
    def __init__(self, kernel_size, stride=none, padding=0):
        super().__init__()
        self.kernel_size = kernel_size
        self.stride = stride
        self.padding = padding
    def forward(self, x):
        return _fx_avg_pool3d(x, self.kernel_size, self.stride, self.padding)

class BatchNorm3d(_BatchNormBase):
    def __init__(self, num_features, eps=0.00001, momentum=0.1):
        super().__init__()
        self._setup(num_features, eps, momentum)
    def forward(self, x):
        return self._bn(_t_wrap(x))
