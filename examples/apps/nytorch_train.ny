# nytorch in real use: an MLP learns a 3-class synthetic dataset (spirals-ish blobs) with mini-batches and
# Adam to >= 95% held-out accuracy; a small CNN tells horizontal from vertical stripes in noisy 8x8 images;
# both are saved, reloaded in fresh models and must predict identically.  Loss curves are printed rounded
# so that the two engines can be compared digit for digit.
import "lib/nytorch.ny"

var seed_state = 2024

def rnd():
    seed_state = (seed_state * 1103515245 + 12345) % 2147483648
    return (seed_state // 256) % 100000 / 100000.0

def gauss():
    # sum of 4 uniforms: bell-ish, mean 2 -> centred, deterministic
    return (rnd() + rnd() + rnd() + rnd() - 2.0)

def make_blobs(n_per):
    var xs = []
    var ys = []
    var centers = [[-1.5, -1.0], [1.5, -1.0], [0.0, 1.8]]
    var c = 0
    while c < 3:
        var i = 0
        while i < n_per:
            xs.append([centers[c][0] + 0.5 * gauss(), centers[c][1] + 0.5 * gauss()])
            ys.append(c)
            i = i + 1
        c = c + 1
    return [xs, ys]

def accuracy(model, xs, ys):
    var pred = model.forward(Tensor(xs)).argmax(1).data
    var ok = 0
    var i = 0
    while i < len(ys):
        if int(pred[i]) == ys[i]:
            ok = ok + 1
        i = i + 1
    return ok / len(ys)

print("== MLP on blobs ==")
torch.manual_seed(11)
var train = make_blobs(60)
var test = make_blobs(40)
var mlp = Sequential(Linear(2, 16), ReLU(), Linear(16, 16), Tanh(), Linear(16, 3))
var opt = Adam(mlp.parameters(), 0.03)
var curve = []
var epoch = 0
while epoch < 40:
    var perm = []
    var i = 0
    while i < 180:
        perm.append(i)
        i = i + 1
    # deterministic shuffle by the LCG
    var j = 179
    while j > 0:
        var k = int(rnd() * (j + 1))
        var t = perm[j]
        perm[j] = perm[k]
        perm[k] = t
        j = j - 1
    var b = 0
    var total = 0.0
    while b < 180:
        var bx = []
        var by = []
        var q = 0
        while q < 30:
            bx.append(train[0][perm[b + q]])
            by.append(train[1][perm[b + q]])
            q = q + 1
        opt.zero_grad()
        var loss = cross_entropy(mlp.forward(Tensor(bx)), by)
        loss.backward()
        opt.step()
        total = total + loss.item()
        b = b + 30
    curve.append(total / 6)
    epoch = epoch + 1
print("loss curve (every 8th):", [round(curve[e], 5) for e in range(0, 40, 8)])
print("first -> last:", round(curve[0], 5), "->", round(curve[39], 5))
var tr_acc = accuracy(mlp, train[0], train[1])
var te_acc = accuracy(mlp, test[0], test[1])
print("train acc:", round(tr_acc, 4), "test acc:", round(te_acc, 4))
if te_acc < 0.95:
    print("FAIL: held-out accuracy below 95%")
    exit(1)
var path = "/tmp/nytorch_app_mlp_" + str(os_getpid()) + ".nyt"
torch.save(mlp.state_dict(), path)
var mlp2 = Sequential(Linear(2, 16), ReLU(), Linear(16, 16), Tanh(), Linear(16, 3))
mlp2.load_state_dict(torch.load(path))
os_remove(path)
var same = mlp2.forward(Tensor(test[0])).data == mlp.forward(Tensor(test[0])).data
print("reloaded model predicts identically:", same, "params:", mlp.num_parameters())

print("== CNN on stripes ==")
def make_img(horizontal, shift):
    var img = []
    var r = 0
    while r < 8:
        var row = []
        var c = 0
        while c < 8:
            var v = 0.0
            if horizontal:
                if (r + shift) % 4 < 2:
                    v = 1.0
            else:
                if (c + shift) % 4 < 2:
                    v = 1.0
            row.append(v + 0.25 * gauss())
            c = c + 1
        img.append(row)
        r = r + 1
    return [img]

def make_set(n):
    var xs = []
    var ys = []
    var i = 0
    while i < n:
        var h = i % 2
        xs.append(make_img(h == 1, i % 4))
        ys.append(h)
        i = i + 1
    return [xs, ys]

torch.manual_seed(5)
var ctrain = make_set(48)
var ctest = make_set(24)
var cnn = Sequential(Conv2d(1, 4, 3, 1, 1), ReLU(), MaxPool2d(2), Conv2d(4, 4, 3, 1, 1), ReLU(), MaxPool2d(2), Flatten(), Linear(16, 2))
var copt = Adam(cnn.parameters(), 0.02)
var ccurve = []
var ce = 0
while ce < 25:
    copt.zero_grad()
    var closs = cross_entropy(cnn.forward(Tensor(ctrain[0])), ctrain[1])
    closs.backward()
    copt.step()
    ccurve.append(closs.item())
    ce = ce + 1
print("cnn loss (every 6th):", [round(ccurve[e], 5) for e in range(0, 25, 6)])
var cacc = accuracy(cnn, ctest[0], ctest[1])
print("cnn test acc:", round(cacc, 4), "params:", cnn.num_parameters())
if cacc < 0.95:
    print("FAIL: cnn accuracy below 95%")
    exit(1)
torch.save(cnn.state_dict(), path)
var cnn2 = Sequential(Conv2d(1, 4, 3, 1, 1), ReLU(), MaxPool2d(2), Conv2d(4, 4, 3, 1, 1), ReLU(), MaxPool2d(2), Flatten(), Linear(16, 2))
cnn2.load_state_dict(torch.load(path))
os_remove(path)
print("cnn reload identical:", cnn2.forward(Tensor(ctest[0])).data == cnn.forward(Tensor(ctest[0])).data)

print("== autograd sanity ==")
var w = Tensor([2.0, -1.0])
w.requires_grad = true
var y = (w * w).sum() + (w * Tensor([3.0, 4.0])).sum()
y.backward()
print("grad of w.w + [3,4].w at [2,-1]:", w.grad.data)
print("OK")
