# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/unittest/__main__.ny - `nython -m unittest [-v] [-f] [-k pat] test_x [test_y.TestC.test_m ...]`
# (lib/unittest/__init__.ny's command line).
import sys
from unittest import _ny_unittest_cli

_ny_unittest_cli(sys.argv)
