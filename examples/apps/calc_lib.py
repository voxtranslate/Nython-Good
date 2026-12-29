"""A small expression calculator (tokenizer + recursive-descent parser + evaluator) used by test_calc.py."""
import math
import operator
import re
from dataclasses import dataclass

TOKEN = re.compile(r"\s*(?:(\d+\.?\d*(?:[eE][+-]?\d+)?)|([A-Za-z_]\w*)|(\*\*|[-+*/%(),^]))")


class CalcError(Exception):
    pass


@dataclass
class Tok:
    kind: str
    text: str
    pos: int


def tokenize(src):
    pos = 0
    out = []
    src = src.rstrip()
    while pos < len(src):
        m = TOKEN.match(src, pos)
        if not m:
            raise CalcError("bad character %r at %d" % (src[pos:].lstrip()[:1], pos))
        num, name, op = m.groups()
        if num is not None:
            out.append(Tok("num", num, m.start(1)))
        elif name is not None:
            out.append(Tok("name", name, m.start(2)))
        else:
            out.append(Tok("op", op, m.start(3)))
        pos = m.end()
    out.append(Tok("end", "", len(src)))
    return out


FUNCS = {"sqrt": math.sqrt, "abs": abs, "max": max, "min": min, "round": round, "sin": math.sin, "log": math.log}
CONSTS = {"pi": math.pi, "e": math.e}
BIN = {"+": operator.add, "-": operator.sub, "*": operator.mul, "/": operator.truediv, "%": operator.mod}


class Parser:
    def __init__(self, src, env=None):
        self.toks = tokenize(src)
        self.i = 0
        self.env = env or {}

    def peek(self):
        return self.toks[self.i]

    def take(self, kind=None, text=None):
        t = self.toks[self.i]
        if (kind and t.kind != kind) or (text and t.text != text):
            raise CalcError("expected %s but found %r at %d" % (text or kind, t.text or "end", t.pos))
        self.i += 1
        return t

    def parse(self):
        v = self.expr()
        self.take("end")
        return v

    def expr(self):
        v = self.term()
        while self.peek().text in ("+", "-"):
            op = self.take().text
            v = BIN[op](v, self.term())
        return v

    def term(self):
        v = self.unary()
        while self.peek().text in ("*", "/", "%"):
            op = self.take().text
            r = self.unary()
            if op in "/%" and r == 0:
                raise CalcError("division by zero")
            v = BIN[op](v, r)
        return v

    def unary(self):
        if self.peek().text == "-":
            self.take()
            return -self.unary()
        if self.peek().text == "+":
            self.take()
            return self.unary()
        return self.power()

    def power(self):
        base = self.atom()
        if self.peek().text in ("**", "^"):
            self.take()
            return base ** self.unary()          # right associative
        return base

    def atom(self):
        t = self.peek()
        if t.kind == "num":
            self.take()
            f = float(t.text)
            return int(f) if f == int(f) and "." not in t.text and "e" not in t.text.lower() else f
        if t.kind == "name":
            self.take()
            if self.peek().text == "(":
                self.take()
                args = []
                if self.peek().text != ")":
                    args.append(self.expr())
                    while self.peek().text == ",":
                        self.take()
                        args.append(self.expr())
                self.take("op", ")")
                if t.text not in FUNCS:
                    raise CalcError("unknown function %s" % t.text)
                return FUNCS[t.text](*args)
            if t.text in self.env:
                return self.env[t.text]
            if t.text in CONSTS:
                return CONSTS[t.text]
            raise CalcError("unknown name %s" % t.text)
        if t.text == "(":
            self.take()
            v = self.expr()
            self.take("op", ")")
            return v
        raise CalcError("unexpected %r at %d" % (t.text or "end", t.pos))


def evaluate(src, env=None):
    return Parser(src, env).parse()


class History:
    """Remembers results; `ans` refers to the last one. The clock is injectable (for tests)."""

    def __init__(self, clock=None, store=None):
        import time
        self.clock = clock or time.time
        self.store = store
        self.items = []

    def run(self, src):
        last = self.items[-1][1] if self.items else 0
        v = evaluate(src, {"ans": last})
        self.items.append((src, v, self.clock()))
        if self.store is not None:
            self.store.save(src, v)
        return v
