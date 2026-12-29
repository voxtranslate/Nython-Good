# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/__main__.ny - `nython -m nyinit ...` (round 92)
import sys
from nyinit.cli import main

sys.exit(main())
