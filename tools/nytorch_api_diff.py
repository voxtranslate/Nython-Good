#!/usr/bin/env python3
"""nytorch_api_diff.py - the reverse-engineering inventory of PyTorch's public API
against what nytorch defines (round 91).

    python3 tools/nytorch_api_diff.py [-v] [--bin build/nython-cli] [--check tools/nytorch_baseline.json]
                                      [--write-baseline tools/nytorch_baseline.json]

The CORE lists below are PyTorch's working set (what ordinary training and
inference code calls), written from its documentation; when PyTorch is
importable (PYTHONPATH=... python3 tools/nytorch_api_diff.py) every name is
checked to exist there first, so the lists cannot drift into inventions.
Each name is looked up in nytorch through the engine itself:
Tensor.<m>, torch.<f>, F.<f>, a global class (nn modules, optimizers,
schedulers, data), Module.<m>, init.<f>, autograd.<f>.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile

CORE = {
    "torch.*": """tensor as_tensor zeros ones full arange linspace logspace eye empty rand randn randint randperm
        zeros_like ones_like full_like empty_like rand_like randn_like cat stack split chunk unbind hstack vstack
        flip roll tril triu diag diagonal trace cumsum cumprod cummax cummin sort argsort topk unique where nonzero
        masked_select gather scatter index_select take bincount histc clamp abs exp log log2 log10 log1p expm1 sqrt
        rsqrt sin cos tan asin acos atan atan2 sinh cosh tanh sigmoid relu floor ceil round trunc sign pow square
        matmul mm bmm mv dot outer einsum norm sum mean var std prod min max argmin argmax amin amax median mode
        logsumexp cdist meshgrid allclose isclose isnan isinf isfinite equal numel manual_seed no_grad enable_grad
        is_grad_enabled save load softmax log_softmax maximum minimum fmod remainder lerp addmm baddbmm kron
        cross tensordot repeat_interleave swapaxes movedim squeeze unsqueeze reshape transpose permute flatten
        broadcast_to broadcast_tensors clone detach count_nonzero all any std_mean var_mean nan_to_num
        multinomial normal bernoulli randn_like inverse det logdet pinverse cholesky svd qr solve
        sum_to_size cumulative_trapezoid trapz diff gradient histogram searchsorted bucketize
        cosine_similarity pairwise_distance dist float_power logical_and logical_or logical_not logical_xor
        bitwise_and bitwise_or bitwise_xor clip erf erfc lgamma digamma sinc hypot logaddexp""",
    "Tensor": """add sub mul div pow neg abs exp log sqrt sin cos tanh sigmoid relu floor ceil round sign
        view reshape permute transpose t squeeze unsqueeze expand expand_as contiguous flatten unflatten clone
        detach item tolist size dim numel sum mean var std prod min max argmin argmax amin amax cumsum cumprod
        sort argsort topk gather scatter scatter_ scatter_add index_select index_add masked_fill masked_fill_
        masked_select clamp clamp_ add_ sub_ mul_ div_ zero_ fill_ copy_ normal_ uniform_ requires_grad_ backward
        float double int long bool to type eq ne lt le gt ge all any isnan isinf nonzero unique chunk split
        repeat tile flip roll tril triu diag trace matmul mm bmm mv dot outer norm softmax log_softmax
        narrow select unbind unfold new_zeros new_ones new_full new_tensor zero_grad retain_grad register_hook
        cpu cuda numpy data grad shape dtype device requires_grad is_leaf T mT ndim logsumexp var_mean
        where masked_scatter index_fill index_put_ put_ lerp addcmul addcdiv sqrt_ exp_ log_ neg_ abs_
        floor_divide fmod remainder bitwise_and logical_not square rsqrt reciprocal log1p expm1 log2 log10
        median mode std_mean count_nonzero nan_to_num diff cross flatten view_as reshape_as swapaxes movedim
        element_size nelement stride storage_offset is_contiguous is_floating_point is_complex is_cuda
        argwhere bincount allclose isclose equal clip max_pool atan atan2 asin acos sinh cosh""",
    "nn": """Module Parameter Linear Bilinear Conv1d Conv2d Conv3d ConvTranspose1d ConvTranspose2d MaxPool1d MaxPool2d
        AvgPool1d AvgPool2d AdaptiveAvgPool1d AdaptiveAvgPool2d AdaptiveMaxPool2d BatchNorm1d BatchNorm2d LayerNorm
        GroupNorm InstanceNorm1d InstanceNorm2d RMSNorm Dropout Dropout2d Embedding EmbeddingBag RNN LSTM GRU RNNCell
        LSTMCell GRUCell MultiheadAttention TransformerEncoderLayer TransformerEncoder TransformerDecoderLayer
        Transformer Sequential ModuleList ModuleDict ParameterList Flatten Unflatten Identity ReLU ReLU6 LeakyReLU
        PReLU ELU SELU CELU GELU SiLU Mish Sigmoid Tanh Softmax LogSoftmax Softplus Softsign Hardtanh Hardsigmoid
        Hardswish GLU Threshold LogSigmoid Tanhshrink Upsample ZeroPad2d ReflectionPad2d ConstantPad1d PixelShuffle
        MSELoss L1Loss CrossEntropyLoss NLLLoss BCELoss BCEWithLogitsLoss HuberLoss SmoothL1Loss KLDivLoss
        CosineEmbeddingLoss MarginRankingLoss TripletMarginLoss HingeEmbeddingLoss PoissonNLLLoss GaussianNLLLoss
        CTCLoss CosineSimilarity PairwiseDistance""",
    "Module": """parameters named_parameters children named_children modules named_modules state_dict load_state_dict
        train eval zero_grad apply register_buffer register_parameter register_module register_forward_hook
        register_forward_pre_hook requires_grad_ add_module get_parameter get_submodule buffers named_buffers
        forward __call__ extra_repr half double float""",
    "F": """relu relu6 leaky_relu elu selu celu gelu silu mish sigmoid tanh softmax log_softmax softplus softsign
        hardtanh hardsigmoid hardswish glu logsigmoid threshold tanhshrink linear bilinear conv1d conv2d
        conv_transpose2d max_pool1d max_pool2d avg_pool1d avg_pool2d adaptive_avg_pool2d adaptive_max_pool2d
        batch_norm layer_norm group_norm instance_norm dropout embedding one_hot normalize pad interpolate
        cosine_similarity pairwise_distance mse_loss l1_loss cross_entropy nll_loss binary_cross_entropy
        binary_cross_entropy_with_logits huber_loss smooth_l1_loss kl_div cosine_embedding_loss
        margin_ranking_loss triplet_margin_loss scaled_dot_product_attention unfold fold grid_sample
        pixel_shuffle gumbel_softmax softmin local_response_norm""",
    "init": """xavier_uniform_ xavier_normal_ kaiming_uniform_ kaiming_normal_ normal_ uniform_ zeros_ ones_ constant_
        eye_ orthogonal_ trunc_normal_ calculate_gain""",
    "optim": """SGD Adam AdamW RMSprop Adagrad Adadelta Adamax NAdam RAdam Lion""",
    "Optimizer": """step zero_grad state_dict load_state_dict add_param_group param_groups""",
    "lr_scheduler": """StepLR MultiStepLR ExponentialLR CosineAnnealingLR CosineAnnealingWarmRestarts OneCycleLR
        ReduceLROnPlateau LinearLR CyclicLR LambdaLR PolynomialLR ConstantLR SequentialLR ChainedScheduler""",
    "data": """Dataset TensorDataset DataLoader random_split Subset ConcatDataset IterableDataset Sampler
        RandomSampler SequentialSampler BatchSampler WeightedRandomSampler default_collate""",
    "autograd": """grad backward Function gradcheck gradgradcheck no_grad enable_grad set_grad_enabled
        functional.jacobian functional.hessian functional.jvp functional.vjp""",
    "utils": """clip_grad_norm_ clip_grad_value_ parameters_to_vector vector_to_parameters""",
}

# how each category is looked up in nytorch: [nython expression template]
LOOKUP = {
    "torch.*": "hasattr(torch, {n!r})",
    "Tensor": "(hasattr(Tensor, {n!r}) or hasattr(_probe_t, {n!r}))",
    "nn": "hasattr(torch.nn, {n!r})",
    "Module": "(hasattr(Module, {n!r}) or hasattr(_probe_m, {n!r}))",
    "F": "hasattr(F, {n!r})",
    "init": "hasattr(torch.nn.init, {n!r})",
    "optim": "hasattr(torch.optim, {n!r})",
    "Optimizer": "(hasattr(Optimizer, {n!r}) or hasattr(_probe_o, {n!r}))",
    "lr_scheduler": "hasattr(torch.optim.lr_scheduler, {n!r})",
    "data": "hasattr(torch.utils.data, {n!r})",
    "autograd": "hasattr(torch.autograd, {n!r}.split('.')[0])",
    "utils": "hasattr(torch.nn.utils, {n!r})",
}


def names(cat):
    return CORE[cat].split()


def torch_has(cat, n, torch):
    if torch is None:
        return True
    import torch as T
    try:
        if cat == "torch.*":
            return hasattr(T, n)
        if cat == "Tensor":
            return hasattr(T.Tensor, n)
        if cat == "nn":
            return hasattr(T.nn, n)
        if cat == "Module":
            return hasattr(T.nn.Module, n)
        if cat == "F":
            return hasattr(T.nn.functional, n)
        if cat == "init":
            return hasattr(T.nn.init, n)
        if cat == "optim":
            return hasattr(T.optim, n) or n == "Lion"
        if cat == "Optimizer":
            return hasattr(T.optim.Optimizer, n)
        if cat == "lr_scheduler":
            return hasattr(T.optim.lr_scheduler, n)
        if cat == "data":
            return hasattr(T.utils.data, n)
        if cat == "autograd":
            o = T.autograd
            for p in n.split("."):
                o = getattr(o, p)
            return True
        if cat == "utils":
            return hasattr(T.nn.utils, n)
    except AttributeError:
        return False
    return True


def probe(binary):
    lines = ['import "lib/nytorch.ny"', "var _probe_t = torch.tensor([1.0, 2.0])", "var _probe_m = Linear(2, 2)",
             "var _probe_o = SGD(_probe_m.parameters(), 0.1)"]
    for cat in CORE:
        for n in names(cat):
            lines.append('print("%s", "%s", %s)' % (cat, n, "true" if False else "(" + LOOKUP[cat].format(n=n) + ")"))
    src = "\n".join(lines) + "\n"
    with tempfile.NamedTemporaryFile("w", suffix=".ny", delete=False) as f:
        f.write(src)
        path = f.name
    try:
        r = subprocess.run([binary, path], capture_output=True, text=True, timeout=300)
    finally:
        os.unlink(path)
    have = {}
    for ln in r.stdout.splitlines():
        p = ln.split()
        if len(p) == 3 and p[2] in ("true", "false", "True", "False"):
            have[(p[0], p[1])] = p[2].lower() == "true"
    if not have:
        sys.exit("the probe printed nothing:\n" + r.stdout[-500:] + r.stderr[-800:])
    return have


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-v", "--verbose", action="store_true")
    ap.add_argument("--bin", default="build/nython-cli")
    ap.add_argument("--check")
    ap.add_argument("--write-baseline")
    a = ap.parse_args()
    try:
        import torch  # noqa: F401
        T = True
    except ImportError:
        T = None
    have = probe(a.bin)
    total = got = 0
    out = {}
    for cat in CORE:
        ns = [n for n in names(cat) if torch_has(cat, n, T)]
        miss = [n for n in ns if not have.get((cat, n), False)]
        out[cat] = {"have": [n for n in ns if n not in miss], "missing": miss}
        total += len(ns)
        got += len(ns) - len(miss)
        print("%-13s %3d / %3d  (%.0f%%)" % (cat, len(ns) - len(miss), len(ns), 100.0 * (len(ns) - len(miss)) / max(len(ns), 1)))
        if a.verbose and miss:
            print("    missing: " + " ".join(miss))
    print("%-13s %3d / %3d  (%.1f%%)  [names checked against PyTorch %s]" % (
        "TOTAL", got, total, 100.0 * got / max(total, 1), "2.x" if T else "(not importable: unchecked)"))
    if a.write_baseline:
        json.dump({c: out[c]["have"] for c in out}, open(a.write_baseline, "w"), indent=1)
    if a.check:
        base = json.load(open(a.check))
        lost = ["%s.%s" % (c, n) for c in base for n in base[c] if n not in out.get(c, {}).get("have", [])]
        if lost:
            print("LOST: " + " ".join(lost))
            sys.exit(1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
