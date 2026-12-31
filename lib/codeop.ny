# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/codeop.ny - Python's codeop: compile source that may be incomplete
# (round 79; lib/code.ny's consoles read with it).
#
#     import codeop
#     codeop.compile_command("if x:")        # None: more input is needed
#     codeop.compile_command("x = 1")        # a code object
#     codeop.compile_command("1 +")          # SyntaxError
#
# compile_command(source, filename="<input>", symbol="single")
#   a code object when the source is complete, None when it is the start
#   of something longer (an open bracket, an unterminated triple-quoted
#   string, a trailing backslash, a line ending in ":", a decorator without
#   its def, a compound statement not yet followed by a newline, a try
#   without its handlers), SyntaxError (or OverflowError / ValueError) when
#   it is wrong whatever follows; a source of blank lines and comments is
#   "pass" (CPython's rules - the same answers for the same inputs).
# Compile()            a compile() that remembers `from __future__` imports
#                      (its flags) for the following calls
# CommandCompiler()    compile_command with that memory
# PyCF_DONT_IMPLY_DEDENT, PyCF_ALLOW_INCOMPLETE_INPUT (their values only)
#
# How "incomplete" is told (round 88): as CPython 3.12's codeop tells it -
# compile() with PyCF_ALLOW_INCOMPLETE_INPUT | PyCF_DONT_IMPLY_DEDENT, then
# with a newline added: CPython's own front end (include/NyPyFront.hpp)
# raises "incomplete input" where its tokenizer or parser ran out of input.
# In "single" mode an expression statement's value is printed by Python's
# compiled code (sys.displayhook); the code objects here run as "exec" -
# a code object made for a single expression carries it as
# `_ny_single_expr`, which lib/code.ny's runcode evaluates and displays.
#
# Not here: __future__ features are found in the source's text, not in the
# code objects' co_flags (they become compile() flags, as CPython's).

__all__ = ["compile_command", "Compile", "CommandCompiler"]

PyCF_DONT_IMPLY_DEDENT = 0x200
PyCF_ALLOW_INCOMPLETE_INPUT = 0x4000

_FEATURES = ["nested_scopes", "generators", "division", "absolute_import", "with_statement",
             "print_function", "unicode_literals", "barry_as_FLUFL", "generator_stop", "annotations"]


import warnings


def _maybe_compile(compiler, source, filename, symbol):
    # Check for source consisting of only blank lines and comments.
    blank = True
    for line in source.split("\n"):
        line = line.strip()
        if line and line[0] != "#":
            blank = False
            break               # Leave it alone.
    if blank:
        if symbol != "eval":
            source = "pass"     # Replace it with a 'pass' statement

    # Disable compiler warnings when checking for incomplete input.
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", (SyntaxWarning, DeprecationWarning))
        try:
            compiler(source, filename, symbol)
        except SyntaxError:  # Let other compile() errors propagate.
            try:
                compiler(source + "\n", filename, symbol)
                return None
            except SyntaxError as e:
                if "incomplete input" in str(e):
                    return None
                # fallthrough

    return compiler(source, filename, symbol, incomplete_input=False)


def _is_syntax_error(err1, err2):
    rep1 = repr(err1)
    rep2 = repr(err2)
    if "was never closed" in rep1 and "was never closed" in rep2:
        return False
    if rep1 == rep2:
        return True
    return False


def _compile(source, filename, symbol, incomplete_input=True):
    flags = 0
    if incomplete_input:
        flags |= PyCF_ALLOW_INCOMPLETE_INPUT
        flags |= PyCF_DONT_IMPLY_DEDENT
    return compile(source, filename, symbol, flags)


def compile_command(source, filename="<input>", symbol="single"):
    r"""Compile a command and determine whether it is incomplete.

    Arguments:

    source -- the source string; may contain \n characters
    filename -- optional filename from which source was read; default
                "<input>"
    symbol -- optional grammar start symbol; "single" (default), "exec"
              or "eval"

    Return value / exceptions raised:

    - Return a code object if the command is complete and valid
    - Return None if the command is incomplete
    - Raise SyntaxError, ValueError or OverflowError if the command is a
      syntax error (OverflowError and ValueError can be produced by
      malformed literals).
    """
    return _maybe_compile(_compile, source, filename, symbol)


class Compile:
    """Instances of this class behave much like the built-in compile
    function, but if one is used to compile text containing a future
    statement, it "remembers" and compiles all subsequent program texts
    with the statement in force."""

    def __init__(self):
        self.flags = PyCF_DONT_IMPLY_DEDENT | PyCF_ALLOW_INCOMPLETE_INPUT
        self.features = []

    def __call__(self, source, filename, symbol, **kwargs):
        if symbol not in ("exec", "eval", "single"):
            raise ValueError("compile() mode must be 'exec', 'eval' or 'single'")
        flags = self.flags
        if kwargs.get("incomplete_input", True) is False:
            flags &= ~PyCF_DONT_IMPLY_DEDENT
            flags &= ~PyCF_ALLOW_INCOMPLETE_INPUT
        codeob = compile(source, filename, symbol, flags, True)
        if symbol == "single":
            try:
                expr = compile(source.strip(), filename, "eval")
                codeob._ny_single_expr = expr
            except SyntaxError:
                pass
        for line in source.split("\n"):
            s = line.strip()
            if s.startswith("from __future__ import"):
                for name in s[len("from __future__ import"):].replace("(", "").replace(")", "").split(","):
                    name = name.strip().split(" ")[0]
                    if name in _FEATURES and name not in self.features:
                        self.features.append(name)
                        # (round 88: as CPython, a feature is a compiler flag
                        # for what follows - a "single" source is one statement)
                        import __future__
                        self.flags |= getattr(__future__, name).compiler_flag
        return codeob


class CommandCompiler:
    """Instances of this class have __call__ methods identical in
    signature to compile_command; the difference is that if the
    instance compiles program text containing a __future__ statement,
    the instance 'remembers' and compiles all subsequent program texts
    with the statement in force."""

    def __init__(self):
        self.compiler = Compile()

    def __call__(self, source, filename="<input>", symbol="single"):
        r"""Compile a command and determine whether it is incomplete.

        Arguments:

        source -- the source string; may contain \n characters
        filename -- optional filename from which source was read;
                    default "<input>"
        symbol -- optional grammar start symbol; "single" (default) or
                  "eval"

        Return value / exceptions raised:

        - Return a code object if the command is complete and valid
        - Return None if the command is incomplete
        - Raise SyntaxError, ValueError or OverflowError if the command is a
          syntax error (OverflowError and ValueError can be produced by
          malformed literals).
        """
        return _maybe_compile(self.compiler, source, filename, symbol)
