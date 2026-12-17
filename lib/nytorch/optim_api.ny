# ─── nytorch optim API ───────────────────────────────────────────────────────
# What torch.optim has and optimizers.ny did not:
#   * param_groups (one dict per group, hyper-parameters editable between
#     steps), several groups per optimizer ( Adam([{"params": a, "lr": 1e-3},
#     {"params": b}], lr=1e-2) ), add_param_group, state_dict/load_state_dict,
#     zero_grad(set_to_none), step(closure)
#   * Adadelta, Adamax, RAdam, ASGD, Rprop, LBFGS
#   * lr_scheduler: CosineAnnealingWarmRestarts, OneCycleLR, PolynomialLR,
#     SequentialLR, ChainedScheduler, MultiplicativeLR, plus state_dict
#   * torch.nn.utils.parameters_to_vector / vector_to_parameters
#
# The existing optimizers keep their own attributes (lr, momentum, ...); a
# group dict is a view over them, refreshed on every read of `param_groups`
# and written back at the start of every step(), so an edit made through the
# dict is seen by the update and the other way round (schedulers go through
# set_lr / get_lr).  A multi-group optimizer is one single-group optimizer per
# group behind a common front (Optimizer.__new__ builds it).

import "lib/nytorch/tensor.ny"
import "lib/nytorch/module.ny"
import "lib/nytorch/optimizers.ny"

# hyper-parameter attribute names a group may carry
var _op_hp_names = ["lr", "momentum", "dampening", "weight_decay", "nesterov", "eps", "alpha", "rho", "lambd", "t0", "etas", "step_sizes", "centered", "amsgrad", "maximize", "lr_decay", "initial_accumulator_value", "history_size", "max_iter", "tolerance_grad", "tolerance_change"]

# per-parameter state attribute names (lists indexed like params) and scalars
var _op_state_names = ["bufs", "m", "v", "sq", "sums", "acc", "u", "prev", "stepsz", "ax", "old_dirs", "old_stps"]
var _op_scalar_names = ["t", "started", "eta", "mu", "n_iter"]

def _op_params_of(o):
    return o.params

def _op_refresh(o):
    # attributes -> group dict (and remember what was written)
    var g = o._pg[0]
    g["params"] = o.params
    var i = 0
    while i < len(_op_hp_names):
        var nm = _op_hp_names[i]
        if hasattr(o, nm):
            g[nm] = getattr(o, nm)
        i = i + 1
    if hasattr(o, "beta1"):
        g["betas"] = (o.beta1, o.beta2)
    o._pgs = dict(g)
    return g

def _op_sync_in(o):
    # group dict -> attributes, for the entries the user edited since the
    # last refresh (an attribute changed directly is left alone)
    if o._pg == none or o._pgs == none:
        return
    var g = o._pg[0]
    var snap = o._pgs
    var i = 0
    while i < len(_op_hp_names):
        var nm = _op_hp_names[i]
        if g.has_key(nm) and hasattr(o, nm) and g[nm] != snap.get(nm, none):
            setattr(o, nm, g[nm])
        i = i + 1
    if g.has_key("betas") and hasattr(o, "beta1") and g["betas"] != snap.get("betas", none):
        o.beta1 = g["betas"][0]
        o.beta2 = g["betas"][1]
    o._pgs = dict(g)

def _op_param_groups(self):
    if self._pg == none:
        self._pg = [{"params": self.params}]
        self._pgs = {}
    _op_sync_in(self)
    _op_refresh(self)
    return self._pg

def _op_get_lr(self):
    _op_sync_in(self)
    return self.lr

def _op_set_lr(self, lr):
    _op_sync_in(self)
    self.lr = lr
    if self._pg != none:
        self._pg[0]["lr"] = lr
        self._pgs["lr"] = lr

def _op_get_last_lr(self):
    return [_op_get_lr(self)]

def _op_zero_grad(self, set_to_none=true):
    var i = 0
    while i < len(self.params):
        var p = self.params[i]
        if set_to_none or p._g == none:
            p._g = none
        elif type(p._g) == "list":
            p._g = nt_full([len(p._g)], 0.0)
        else:
            p._g = 0.0
        i = i + 1

def _op_state_dict(self):
    _op_param_groups(self)
    var st = {}
    var n = len(self.params)
    var i = 0
    while i < n:
        var entry = {}
        var k = 0
        while k < len(_op_state_names):
            var nm = _op_state_names[k]
            if hasattr(self, nm):
                var v = getattr(self, nm)
                if type(v) == "list" and len(v) == n:
                    entry[nm] = list(v[i]) if type(v[i]) == "list" else v[i]
            k = k + 1
        if len(entry) > 0:
            st[i] = entry
        i = i + 1
    var scalars = {}
    var s = 0
    while s < len(_op_scalar_names):
        var nm2 = _op_scalar_names[s]
        if hasattr(self, nm2):
            var sv = getattr(self, nm2)
            if type(sv) == "list":
                sv = list(sv)
            scalars[nm2] = sv
        s = s + 1
    var g = dict(self._pg[0])
    g["params"] = list(range(n))
    return {"state": st, "param_groups": [g], "scalars": scalars}

def _op_load_state_dict(self, sd):
    var n = len(self.params)
    var st = sd["state"]
    var i = 0
    while i < n:
        if st.has_key(i):
            var entry = st[i]
            var names = list(entry.keys())
            var k = 0
            while k < len(names):
                var nm = names[k]
                var v = getattr(self, nm)
                var src = entry[nm]
                if type(src) == "list":
                    v[i] = list(src)
                else:
                    v[i] = src
                k = k + 1
        i = i + 1
    var scalars = sd.get("scalars", {})
    var keys = list(scalars.keys())
    i = 0
    while i < len(keys):
        var sv = scalars[keys[i]]
        if type(sv) == "list":
            sv = list(sv)
        setattr(self, keys[i], sv)
        i = i + 1
    var g = sd["param_groups"][0]
    self._pg = [{"params": self.params}]
    self._pgs = dict(self._pg[0])
    var gk = list(g.keys())
    i = 0
    while i < len(gk):
        if gk[i] != "params":
            self._pg[0][gk[i]] = g[gk[i]]
        i = i + 1
    _op_sync_in(self)

def _op_add_param_group(self, group):
    var ps = group["params"]
    if isinstance(ps, Tensor):
        ps = [ps]
    var g = _op_param_groups(self)
    var keys = list(group.keys())
    var i = 0
    while i < len(keys):
        var k = keys[i]
        if k != "params" and g[0].has_key(k) and g[0][k] != group[k]:
            raise NotImplementedError("add_param_group with different hyper-parameters: build the optimizer with a list of groups instead (Optimizer([{'params': a, 'lr': ...}, {'params': b}]))")
        i = i + 1
    var more = _o_list_params(ps)
    var n0 = len(self.params)
    self.params = self.params + more
    # grow the per-parameter state
    var s = 0
    while s < len(_op_state_names):
        var nm = _op_state_names[s]
        if hasattr(self, nm):
            var v = getattr(self, nm)
            if type(v) == "list" and len(v) == n0:
                var j = 0
                while j < len(more):
                    v.append(nt_full([len(_o_data_list(more[j]))], 0.0))
                    j = j + 1
        s = s + 1
    if hasattr(self, "started"):
        var j2 = 0
        while j2 < len(more):
            self.started.append(false)
            j2 = j2 + 1
    self._pg = none

def _op_wrap_step(orig):
    def step(self, *a, **kw):
        var loss = none
        var args = a
        if len(args) > 0 and callable(args[0]):
            var gm = is_grad_enabled()
            set_grad_enabled(true)
            loss = args[0]()
            set_grad_enabled(gm)
            args = args[1:]
        _op_sync_in(self)
        var r = orig(self, *args, **kw)
        if loss != none:
            return loss
        return r
    return step

# a multi-group front over one optimizer per group
class _MultiOpt:
    def __init__(self, cls, groups, args, kw):
        self._cls = cls
        self._args = args
        self._kw = kw
        self.subs = []
        self._pg = []
        var i = 0
        while i < len(groups):
            self._add(groups[i])
            i = i + 1

    def _add(self, g):
        var gk = dict(self._kw)
        var keys = list(g.keys())
        var j = 0
        while j < len(keys):
            if keys[j] != "params":
                gk[keys[j]] = g[keys[j]]
            j = j + 1
        var ps = g["params"]
        if isinstance(ps, Tensor):
            ps = [ps]
        var sub = self._cls(ps, *self._args, **gk)
        self.subs.append(sub)
        self._pg.append(sub)

    def param_groups_list(self):
        var out = []
        var i = 0
        while i < len(self.subs):
            out.append(_op_param_groups(self.subs[i])[0])
            i = i + 1
        return out

    def step(self, closure=none):
        var loss = none
        if closure != none:
            var gm = is_grad_enabled()
            set_grad_enabled(true)
            loss = closure()
            set_grad_enabled(gm)
        var i = 0
        while i < len(self.subs):
            self.subs[i].step()
            i = i + 1
        return loss

    def zero_grad(self, set_to_none=true):
        var i = 0
        while i < len(self.subs):
            _op_zero_grad(self.subs[i], set_to_none)
            i = i + 1

    def get_lr(self):
        return _op_get_lr(self.subs[0])

    def set_lr(self, lr):
        var old = _op_get_lr(self.subs[0])
        var i = 0
        while i < len(self.subs):
            var cur = _op_get_lr(self.subs[i])
            var nv = lr
            if old != 0:
                nv = cur * lr / old
            _op_set_lr(self.subs[i], nv)
            i = i + 1

    def get_last_lr(self):
        return [_op_get_lr(s) for s in self.subs]

    def state_dict(self):
        return {"groups": [_op_state_dict(s) for s in self.subs]}

    def load_state_dict(self, sd):
        var i = 0
        while i < len(self.subs):
            _op_load_state_dict(self.subs[i], sd["groups"][i])
            i = i + 1

    def add_param_group(self, group):
        self._add(group)

    def params_all(self):
        var out = []
        var i = 0
        while i < len(self.subs):
            out = out + self.subs[i].params
            i = i + 1
        return out

def _mo_groups(self):
    return self.param_groups_list()

_MultiOpt.param_groups = property(_mo_groups)

def _op_new(cls, params=none, *args, **kw):
    if type(params) == "list" and len(params) > 0 and type(params[0]) == "map":
        return _MultiOpt(cls, params, args, kw)
    return object.__new__(cls)

def _op_install():
    Optimizer.__new__ = _op_new
    Optimizer._pg = none
    Optimizer._init_lr = none
    Optimizer._pgs = none
    Optimizer.param_groups = property(_op_param_groups)
    Optimizer.get_lr = _op_get_lr
    Optimizer.set_lr = _op_set_lr
    Optimizer.get_last_lr = _op_get_last_lr
    Optimizer.zero_grad = _op_zero_grad
    Optimizer.state_dict = _op_state_dict
    Optimizer.load_state_dict = _op_load_state_dict
    Optimizer.add_param_group = _op_add_param_group
    Optimizer.defaults = property(_op_defaults)
    var cs = [SGD, Adam, AdamW, RMSprop, Adagrad]
    var i = 0
    while i < len(cs):
        cs[i].step = _op_wrap_step(cs[i].step)
        i = i + 1

def _op_defaults(self):
    return dict(_op_param_groups(self)[0])

# ── vector helpers over flat lists ──────────────────────────────────────────
def _ov(op, a, b):
    return nt_binary(op, a, [len(a)], b, [len(a)])[0]

def _ovs(op, a, s):
    return nt_binary(op, a, [len(a)], s, [])[0]

def _ovu(op, a):
    return nt_unary(op, a)

def _ov_params(self, i):
    # (data list, grad list) of parameter i, with weight decay folded in
    var p = self.params[i]
    var dl = _o_data_list(p)
    var g = _o_grad_list(p)
    return [dl, g]

class Adadelta(Optimizer):
    def __init__(self, params, lr=1.0, rho=0.9, eps=0.000001, weight_decay=0.0, maximize=false):
        self.params = _o_list_params(params)
        self.lr = lr
        self.rho = rho
        self.eps = eps
        self.weight_decay = weight_decay
        self.maximize = maximize
        self.sq = _o_state(len(self.params), self.params)
        self.acc = _o_state(len(self.params), self.params)
    def step(self):
        var i = 0
        while i < len(self.params):
            var p = self.params[i]
            if p._g != none:
                var dl = _o_data_list(p)
                var g = _o_grad_list(p)
                if self.maximize:
                    g = _ovs("mul", g, -1.0)
                if self.weight_decay != 0:
                    g = _ov("add", g, _ovs("mul", dl, self.weight_decay))
                self.sq[i] = _ov("add", _ovs("mul", self.sq[i], self.rho), _ovs("mul", _ov("mul", g, g), 1.0 - self.rho))
                var std = _ovu("sqrt", _ovs("add", self.sq[i], self.eps))
                var delta = _ov("mul", _ov("div", _ovu("sqrt", _ovs("add", self.acc[i], self.eps)), std), g)
                self.acc[i] = _ov("add", _ovs("mul", self.acc[i], self.rho), _ovs("mul", _ov("mul", delta, delta), 1.0 - self.rho))
                nt_copy_(dl, _ov("sub", dl, _ovs("mul", delta, self.lr)))
                _o_write_back(p, dl)
            i = i + 1

class Adamax(Optimizer):
    def __init__(self, params, lr=0.002, betas=none, eps=0.00000001, weight_decay=0.0):
        self.params = _o_list_params(params)
        self.lr = lr
        self.beta1 = 0.9
        self.beta2 = 0.999
        if betas != none:
            self.beta1 = betas[0]
            self.beta2 = betas[1]
        self.eps = eps
        self.weight_decay = weight_decay
        self.t = 0
        self.m = _o_state(len(self.params), self.params)
        self.u = _o_state(len(self.params), self.params)
    def step(self):
        self.t = self.t + 1
        var i = 0
        while i < len(self.params):
            var p = self.params[i]
            if p._g != none:
                var dl = _o_data_list(p)
                var g = _o_grad_list(p)
                if self.weight_decay != 0:
                    g = _ov("add", g, _ovs("mul", dl, self.weight_decay))
                self.m[i] = _ov("add", _ovs("mul", self.m[i], self.beta1), _ovs("mul", g, 1.0 - self.beta1))
                self.u[i] = _ov("max", _ovs("mul", self.u[i], self.beta2), _ovs("add", _ovu("abs", g), self.eps))
                var clr = self.lr / (1.0 - self.beta1 ** self.t)
                nt_copy_(dl, _ov("sub", dl, _ovs("mul", _ov("div", self.m[i], self.u[i]), clr)))
                _o_write_back(p, dl)
            i = i + 1

class RAdam(Optimizer):
    def __init__(self, params, lr=0.001, betas=none, eps=0.00000001, weight_decay=0.0, decoupled_weight_decay=false):
        self.params = _o_list_params(params)
        self.lr = lr
        self.beta1 = 0.9
        self.beta2 = 0.999
        if betas != none:
            self.beta1 = betas[0]
            self.beta2 = betas[1]
        self.eps = eps
        self.weight_decay = weight_decay
        self.decoupled = decoupled_weight_decay
        self.t = 0
        self.m = _o_state(len(self.params), self.params)
        self.v = _o_state(len(self.params), self.params)
    def step(self):
        self.t = self.t + 1
        var t = self.t
        var b1 = self.beta1
        var b2 = self.beta2
        var bc1 = 1.0 - b1 ** t
        var bc2 = 1.0 - b2 ** t
        var rho_inf = 2.0 / (1.0 - b2) - 1.0
        var rho_t = rho_inf - 2.0 * t * (b2 ** t) / bc2
        var i = 0
        while i < len(self.params):
            var p = self.params[i]
            if p._g != none:
                var dl = _o_data_list(p)
                var g = _o_grad_list(p)
                if self.weight_decay != 0:
                    if self.decoupled:
                        nt_copy_(dl, _ovs("mul", dl, 1.0 - self.lr * self.weight_decay))
                    else:
                        g = _ov("add", g, _ovs("mul", dl, self.weight_decay))
                self.m[i] = _ov("add", _ovs("mul", self.m[i], b1), _ovs("mul", g, 1.0 - b1))
                self.v[i] = _ov("add", _ovs("mul", self.v[i], b2), _ovs("mul", _ov("mul", g, g), 1.0 - b2))
                var mhat = _ovs("div", self.m[i], bc1)
                if rho_t > 5.0:
                    var rect = sqrt((rho_t - 4.0) * (rho_t - 2.0) * rho_inf / ((rho_inf - 4.0) * (rho_inf - 2.0) * rho_t))
                    var denom = _ovs("add", _ovu("sqrt", self.v[i]), self.eps)
                    var adaptive = nt_binary("div", sqrt(bc2), [], denom, [len(denom)])[0]
                    nt_copy_(dl, _ov("sub", dl, _ovs("mul", _ov("mul", mhat, adaptive), self.lr * rect)))
                else:
                    nt_copy_(dl, _ov("sub", dl, _ovs("mul", mhat, self.lr)))
                _o_write_back(p, dl)
            i = i + 1

class ASGD(Optimizer):
    def __init__(self, params, lr=0.01, lambd=0.0001, alpha=0.75, t0=1000000.0, weight_decay=0.0):
        self.params = _o_list_params(params)
        self.lr = lr
        self.lambd = lambd
        self.alpha = alpha
        self.t0 = t0
        self.weight_decay = weight_decay
        self.t = 0
        self.eta = lr
        self.mu = 1.0
        self.ax = _o_state(len(self.params), self.params)
    def step(self):
        self.t = self.t + 1
        var i = 0
        while i < len(self.params):
            var p = self.params[i]
            if p._g != none:
                var dl = _o_data_list(p)
                var g = _o_grad_list(p)
                if self.weight_decay != 0:
                    g = _ov("add", g, _ovs("mul", dl, self.weight_decay))
                nt_copy_(dl, _ovs("mul", dl, 1.0 - self.lambd * self.eta))
                nt_copy_(dl, _ov("sub", dl, _ovs("mul", g, self.eta)))
                if self.mu != 1.0:
                    self.ax[i] = _ov("add", self.ax[i], _ovs("mul", _ov("sub", dl, self.ax[i]), self.mu))
                else:
                    self.ax[i] = list(dl)
                _o_write_back(p, dl)
            i = i + 1
        self.eta = self.lr / ((1.0 + self.lambd * self.lr * self.t) ** self.alpha)
        var d = self.t - self.t0
        if d < 0:
            d = 0
        self.mu = 1.0 / (1.0 if d < 1 else d)

class Rprop(Optimizer):
    def __init__(self, params, lr=0.01, etas=none, step_sizes=none):
        self.params = _o_list_params(params)
        self.lr = lr
        self.etas = (0.5, 1.2)
        if etas != none:
            self.etas = etas
        self.step_sizes = (0.000001, 50.0)
        if step_sizes != none:
            self.step_sizes = step_sizes
        self.prev = _o_state(len(self.params), self.params)
        self.stepsz = []
        var i = 0
        while i < len(self.params):
            self.stepsz.append(nt_full([len(_o_data_list(self.params[i]))], lr))
            i = i + 1
    def step(self):
        var i = 0
        while i < len(self.params):
            var p = self.params[i]
            if p._g != none:
                var dl = _o_data_list(p)
                var g = _o_grad_list(p)
                var sg = _ov("mul", g, self.prev[i])
                var pos = _ovs("gt", sg, 0.0)
                var neg = _ovs("lt", sg, 0.0)
                var grown = _ovs("min", _ovs("mul", self.stepsz[i], self.etas[1]), self.step_sizes[1])
                var shrunk = _ovs("max", _ovs("mul", self.stepsz[i], self.etas[0]), self.step_sizes[0])
                var keep = nt_binary("sub", 1.0, [], _ov("add", pos, neg), [len(pos)])[0]
                self.stepsz[i] = _ov("add", _ov("add", _ov("mul", pos, grown), _ov("mul", neg, shrunk)), _ov("mul", keep, self.stepsz[i]))
                var g2 = _ov("mul", g, nt_binary("sub", 1.0, [], neg, [len(neg)])[0])
                nt_copy_(dl, _ov("sub", dl, _ov("mul", _ovu("sign", g2), self.stepsz[i])))
                self.prev[i] = g2
                _o_write_back(p, dl)
            i = i + 1

# L-BFGS (Nocedal & Wright, ch. 7; two-loop recursion), single group, optional
# strong-Wolfe-free backtracking: step(closure) with the same call pattern as
# torch.optim.LBFGS (the closure re-evaluates the loss and calls backward).
class LBFGS(Optimizer):
    def __init__(self, params, lr=1.0, max_iter=20, max_eval=none, tolerance_grad=0.0000001, tolerance_change=0.000000001, history_size=100, line_search_fn=none):
        self.params = _o_list_params(params)
        self.lr = lr
        self.max_iter = max_iter
        self.max_eval = max_eval if max_eval != none else max_iter * 5 // 4
        self.tolerance_grad = tolerance_grad
        self.tolerance_change = tolerance_change
        self.history_size = history_size
        self.line_search_fn = line_search_fn
        self.old_dirs = []
        self.old_stps = []
        self.n_iter = 0

    def _flat_grad(self):
        var out = []
        var i = 0
        while i < len(self.params):
            var p = self.params[i]
            if p._g == none:
                out = out + [0.0] * len(_o_data_list(p))
            else:
                out = out + list(_o_grad_list(p))
            i = i + 1
        return out

    def _flat_params(self):
        var out = []
        var i = 0
        while i < len(self.params):
            out = out + list(_o_data_list(self.params[i]))
            i = i + 1
        return out

    def _set_params(self, flat):
        var k = 0
        var i = 0
        while i < len(self.params):
            var p = self.params[i]
            var dl = _o_data_list(p)
            var n = len(dl)
            nt_copy_(dl, flat[k:k + n])
            _o_write_back(p, dl)
            k = k + n
            i = i + 1

    def _dot(self, a, b):
        return _ovs_sum(_ov("mul", a, b))

    def step(self, closure=none):
        if closure == none:
            raise RuntimeError("LBFGS.step() needs a closure that re-evaluates the model and returns the loss")
        var loss0 = closure()
        var loss = float(loss0.item())
        var evals = 1
        var g = self._flat_grad()
        var gmax = 0.0
        var q0 = 0
        while q0 < len(g):
            if abs(g[q0]) > gmax:
                gmax = abs(g[q0])
            q0 = q0 + 1
        if gmax <= self.tolerance_grad:
            return loss
        var d = none
        var t = self.lr
        var prev_g = none
        var prev_loss = loss
        var it = 0
        while it < self.max_iter:
            it = it + 1
            self.n_iter = self.n_iter + 1
            if self.n_iter == 1 or len(self.old_dirs) == 0:
                d = _ovs("mul", g, -1.0)
            else:
                # two-loop recursion
                var q = _ovs("mul", g, -1.0)
                var al = []
                var k = len(self.old_dirs) - 1
                while k >= 0:
                    var ro = 1.0 / self._dot(self.old_dirs[k], self.old_stps[k])
                    var a = self._dot(self.old_stps[k], q) * ro
                    al.append(a)
                    q = _ov("sub", q, _ovs("mul", self.old_dirs[k], a))
                    k = k - 1
                var ys = self._dot(self.old_dirs[len(self.old_dirs) - 1], self.old_stps[len(self.old_stps) - 1])
                var yy = self._dot(self.old_dirs[len(self.old_dirs) - 1], self.old_dirs[len(self.old_dirs) - 1])
                d = _ovs("mul", q, ys / yy)
                al.reverse()
                k = 0
                while k < len(self.old_dirs):
                    var ro2 = 1.0 / self._dot(self.old_dirs[k], self.old_stps[k])
                    var be = self._dot(self.old_dirs[k], d) * ro2
                    d = _ov("add", d, _ovs("mul", self.old_stps[k], al[k] - be))
                    k = k + 1
            prev_g = list(g)
            prev_loss = loss
            var gtd = self._dot(g, d)
            if gtd > -self.tolerance_change:
                break
            if self.n_iter == 1:
                var gs = _ovs_sum(_ovu("abs", g))
                t = min(1.0, 1.0 / gs) * self.lr
            else:
                t = self.lr
            var x0 = self._flat_params()
            # backtracking on the Armijo condition
            var tt = t
            var tries = 0
            var ok = false
            while tries < 20:
                self._set_params(_ov("add", x0, _ovs("mul", d, tt)))
                loss = float(closure().item())
                evals = evals + 1
                if loss <= prev_loss + 0.0001 * tt * gtd or self.line_search_fn == none and tries == 0:
                    ok = true
                    break
                tt = tt * 0.5
                tries = tries + 1
            g = self._flat_grad()
            var s = _ovs("mul", d, tt)
            var y = _ov("sub", g, prev_g)
            var ys2 = self._dot(y, s)
            if ys2 > 0.0000000001:
                if len(self.old_dirs) == self.history_size:
                    self.old_dirs.pop(0)
                    self.old_stps.pop(0)
                self.old_dirs.append(y)
                self.old_stps.append(s)
            var gm = 0.0
            var q1 = 0
            while q1 < len(g):
                if abs(g[q1]) > gm:
                    gm = abs(g[q1])
                q1 = q1 + 1
            if gm <= self.tolerance_grad:
                break
            if evals >= self.max_eval:
                break
            var dm = 0.0
            var q2 = 0
            while q2 < len(s):
                if abs(s[q2]) > dm:
                    dm = abs(s[q2])
                q2 = q2 + 1
            if dm <= self.tolerance_change:
                break
            if abs(loss - prev_loss) < self.tolerance_change:
                break
        return loss0

def _ovs_sum(a):
    var s = 0.0
    var i = 0
    while i < len(a):
        s = s + a[i]
        i = i + 1
    return s

# ── LR schedulers ───────────────────────────────────────────────────────────
class _SchedBase:
    # shared: last_epoch, state_dict
    def _set(self, lr):
        self.optimizer.set_lr(lr)
        self._last = lr
        return lr
    def get_last_lr(self):
        return [self._last]
    def state_dict(self):
        var out = {}
        var ks = list(self.fields())
        var i = 0
        while i < len(ks):
            if ks[i] != "optimizer" and ks[i] != "lr_lambda":
                out[ks[i]] = getattr(self, ks[i])
            i = i + 1
        return out
    def load_state_dict(self, sd):
        var ks = list(sd.keys())
        var i = 0
        while i < len(ks):
            setattr(self, ks[i], sd[ks[i]])
            i = i + 1

class CosineAnnealingWarmRestarts(_SchedBase):
    def __init__(self, optimizer, T_0, T_mult=1, eta_min=0.0):
        self.optimizer = optimizer
        self.T_0 = T_0
        self.T_i = T_0
        self.T_mult = T_mult
        self.eta_min = eta_min
        self.base_lr = _sch_base(optimizer)
        self.T_cur = 0
        self.last_epoch = 0
        self._last = self.base_lr
    def step(self, epoch=none):
        if epoch == none:
            self.last_epoch = self.last_epoch + 1
            self.T_cur = self.T_cur + 1
            if self.T_cur >= self.T_i:
                self.T_cur = self.T_cur - self.T_i
                self.T_i = self.T_i * self.T_mult
        else:
            self.last_epoch = int(epoch)
            if epoch >= self.T_0:
                if self.T_mult == 1:
                    self.T_cur = epoch % self.T_0
                else:
                    var n = int(log(epoch / self.T_0 * (self.T_mult - 1) + 1) / log(self.T_mult))
                    self.T_cur = epoch - self.T_0 * (self.T_mult ** n - 1) / (self.T_mult - 1)
                    self.T_i = self.T_0 * self.T_mult ** n
            else:
                self.T_i = self.T_0
                self.T_cur = epoch
        return self._set(self.eta_min + (self.base_lr - self.eta_min) * (1.0 + cos(3.141592653589793 * self.T_cur / self.T_i)) / 2.0)

class PolynomialLR(_SchedBase):
    def __init__(self, optimizer, total_iters=5, power=1.0):
        self.optimizer = optimizer
        self.total_iters = total_iters
        self.power = power
        self.base_lr = _sch_base(optimizer)
        self.last_epoch = 0
        self._last = optimizer.get_lr()
    def step(self):
        self.last_epoch = self.last_epoch + 1
        var e = self.last_epoch
        if e > self.total_iters:
            return self._last
        var decay = ((1.0 - float(e) / self.total_iters) / (1.0 - float(e - 1) / self.total_iters)) ** self.power
        return self._set(self.optimizer.get_lr() * decay)

class MultiplicativeLR(_SchedBase):
    def __init__(self, optimizer, lr_lambda):
        self.optimizer = optimizer
        self.lr_lambda = lr_lambda
        self.last_epoch = 0
        self._last = optimizer.get_lr()
    def step(self):
        self.last_epoch = self.last_epoch + 1
        return self._set(self.optimizer.get_lr() * self.lr_lambda(self.last_epoch))

class OneCycleLR(_SchedBase):
    # Smith & Topin 2019, super-convergence: warm up to max_lr, anneal far below
    def __init__(self, optimizer, max_lr, total_steps=none, epochs=none, steps_per_epoch=none, pct_start=0.3, anneal_strategy="cos", div_factor=25.0, final_div_factor=10000.0, three_phase=false):
        self.optimizer = optimizer
        self.total_steps = total_steps
        if total_steps == none:
            self.total_steps = epochs * steps_per_epoch
        self.max_lr = max_lr
        self.initial_lr = max_lr / div_factor
        self.min_lr = self.initial_lr / final_div_factor
        self.pct_start = pct_start
        self.anneal = anneal_strategy
        self.three_phase = three_phase
        self.last_epoch = 0
        self._last = self.initial_lr
        optimizer.set_lr(self.initial_lr)
    def _interp(self, a, b, pct):
        if self.anneal == "cos":
            return b + (a - b) / 2.0 * (cos(3.141592653589793 * pct) + 1.0)
        return (b - a) * pct + a
    def step(self):
        self.last_epoch = self.last_epoch + 1
        var s = self.last_epoch
        var total = float(self.total_steps)
        var lr = 0.0
        if self.three_phase:
            var e1 = self.pct_start * total - 1.0
            var e2 = 2.0 * self.pct_start * total - 2.0
            if s <= e1:
                lr = self._interp(self.initial_lr, self.max_lr, s / e1)
            elif s <= e2:
                lr = self._interp(self.max_lr, self.initial_lr, (s - e1) / (e2 - e1))
            else:
                lr = self._interp(self.initial_lr, self.min_lr, (s - e2) / (total - 1.0 - e2))
        else:
            var e1b = self.pct_start * total - 1.0
            if s <= e1b:
                lr = self._interp(self.initial_lr, self.max_lr, s / e1b)
            else:
                lr = self._interp(self.max_lr, self.min_lr, (s - e1b) / (total - 1.0 - e1b))
        return self._set(lr)

def _sched_epoch0(sch, base):
    # put a scheduler back at its epoch 0 and give the lr it has there
    var o = sch.optimizer
    if hasattr(sch, "last_epoch"):
        sch.last_epoch = 0
    if hasattr(sch, "epoch"):
        sch.epoch = 0
    if hasattr(sch, "t"):
        sch.t = 0
    if hasattr(sch, "T_cur"):
        sch.T_cur = 0
        sch.T_i = sch.T_0
    var lr = base
    if hasattr(sch, "start_factor"):
        lr = base * sch.start_factor
    elif hasattr(sch, "factor") and hasattr(sch, "total_iters"):
        lr = base * sch.factor
    elif hasattr(sch, "fn"):
        lr = base * sch.fn(0)
    elif hasattr(sch, "lr_lambda"):
        lr = base * sch.lr_lambda(0)
    o.set_lr(lr)

class SequentialLR(_SchedBase):
    def __init__(self, optimizer, schedulers, milestones, last_epoch=-1):
        self.optimizer = optimizer
        self.schedulers = schedulers
        self.milestones = milestones
        self.last_epoch = 0
        # every scheduler's constructor moved the lr: start over from the
        # initial lr and put the first scheduler at its epoch 0
        _sched_epoch0(schedulers[0], _sch_base(optimizer))
        self._last = optimizer.get_lr()
    def step(self):
        self.last_epoch = self.last_epoch + 1
        var idx = 0
        while idx < len(self.milestones) and self.last_epoch >= self.milestones[idx]:
            idx = idx + 1
        var sch = self.schedulers[idx]
        if idx > 0 and self.milestones[idx - 1] == self.last_epoch:
            _sched_epoch0(sch, _sch_base(self.optimizer))
        else:
            sch.step()
        self._last = self.optimizer.get_lr()
        return self._last
    def state_dict(self):
        return {"last_epoch": self.last_epoch, "_last": self._last}

class ChainedScheduler(_SchedBase):
    def __init__(self, schedulers, optimizer=none):
        self.schedulers = schedulers
        self.optimizer = optimizer if optimizer != none else schedulers[0].optimizer
        self._last = self.optimizer.get_lr()
    def step(self):
        var i = 0
        while i < len(self.schedulers):
            self.schedulers[i].step()
            i = i + 1
        self._last = self.optimizer.get_lr()
        return self._last
    def state_dict(self):
        return {"_last": self._last}

# ── torch.nn.utils ──────────────────────────────────────────────────────────
def parameters_to_vector(parameters):
    var ps = _o_list_params(parameters)
    var flat = []
    var i = 0
    while i < len(ps):
        flat.append(_t_reshape(ps[i], [-1]))
        i = i + 1
    return _t_cat(flat, 0)

def vector_to_parameters(vec, parameters):
    var ps = _o_list_params(parameters)
    var v = _t_flat(_t_wrap(vec).data)
    var k = 0
    var i = 0
    while i < len(ps):
        var n = _t_numel(ps[i].shape)
        var piece = v[k:k + n]
        if type(ps[i].data) == "list":
            nt_copy_(ps[i].data, piece)
        else:
            ps[i].data = piece[0]
        k = k + n
        i = i + 1

def get_total_norm(tensors, norm_type=2.0):
    var ts = _o_list_params(tensors)
    var total = 0.0
    var i = 0
    while i < len(ts):
        if ts[i]._g != none:
            total = total + nt_sqnorm(_o_grad_list(ts[i]))
        i = i + 1
    return sqrt(total)

_op_install()
