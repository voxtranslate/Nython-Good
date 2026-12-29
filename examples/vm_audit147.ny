# nython: python
# examples/vm_audit147.ny - round 92: complex.__format__ (every spec, 315 results from python3.12), os.path.splitroot (3.12),
# `%x` of a float, min()/max() of nothing, a builtin value type's __init__ calling super().__init__(v),
# _collections_abc's type names, an exception caught and read. Python-language: passes under python3.12 too.
import os, sys, _collections_abc

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


def err(fn):
    try:
        fn()
    except BaseException as e:
        return type(e).__name__ + ": " + str(e)
    return None


CF = [
    (complex(1, 2), '', '(1+2j)'),
    (complex(1, 2), '.3', '(1+2j)'),
    (complex(1, 2), '10', '    (1+2j)'),
    (complex(1, 2), '.3g', '1+2j'),
    (complex(1, 2), 'e', '1.000000e+00+2.000000e+00j'),
    (complex(1, 2), '.2e', '1.00e+00+2.00e+00j'),
    (complex(1, 2), 'f', '1.000000+2.000000j'),
    (complex(1, 2), '.1f', '1.0+2.0j'),
    (complex(1, 2), '+', '(+1+2j)'),
    (complex(1, 2), '+.2f', '+1.00+2.00j'),
    (complex(1, 2), ' .1f', ' 1.0+2.0j'),
    (complex(1, 2), 'g', '1+2j'),
    (complex(1, 2), '10.3f', '1.000+2.000j'),
    (complex(1, 2), '<12', '(1+2j)      '),
    (complex(1, 2), '^12', '   (1+2j)   '),
    (complex(1, 2), '*>14.1f', '******1.0+2.0j'),
    (complex(1, 2), '#g', '1.00000+2.00000j'),
    (complex(1, 2), '.0f', '1+2j'),
    (complex(1, 2), '#.0f', '1.+2.j'),
    (complex(1, 2), ',f', '1.000000+2.000000j'),
    (complex(1, 2), '08.3f', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(1, 2), '=10', "!ValueError: '=' alignment flag is not allowed in complex format specifier"),
    (complex(1, 2), 'x', "!ValueError: Unknown format code 'x' for object of type 'complex'"),
    (complex(1, 2), 'n', '1+2j'),
    (complex(1, 2), '.3n', '1+2j'),
    (complex(1, 2), 'E', '1.000000E+00+2.000000E+00j'),
    (complex(1, 2), 'G', '1+2j'),
    (complex(1, 2), 'F', '1.000000+2.000000j'),
    (complex(1, 2), '_f', '1.000000+2.000000j'),
    (complex(1, 2), '+g', '+1+2j'),
    (complex(1, 2), '.10', '(1+2j)'),
    (complex(1, 2), '.15g', '1+2j'),
    (complex(1, 2), '<+10.1e', '+1.0e+00+2.0e+00j'),
    (complex(1, 2), '010', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(1, 2), 'ZZ', "!ValueError: Invalid format specifier 'ZZ' for object of type 'complex'"),
    (complex(0, 3), '', '3j'),
    (complex(0, 3), '.3', '3j'),
    (complex(0, 3), '10', '        3j'),
    (complex(0, 3), '.3g', '0+3j'),
    (complex(0, 3), 'e', '0.000000e+00+3.000000e+00j'),
    (complex(0, 3), '.2e', '0.00e+00+3.00e+00j'),
    (complex(0, 3), 'f', '0.000000+3.000000j'),
    (complex(0, 3), '.1f', '0.0+3.0j'),
    (complex(0, 3), '+', '+3j'),
    (complex(0, 3), '+.2f', '+0.00+3.00j'),
    (complex(0, 3), ' .1f', ' 0.0+3.0j'),
    (complex(0, 3), 'g', '0+3j'),
    (complex(0, 3), '10.3f', '0.000+3.000j'),
    (complex(0, 3), '<12', '3j          '),
    (complex(0, 3), '^12', '     3j     '),
    (complex(0, 3), '*>14.1f', '******0.0+3.0j'),
    (complex(0, 3), '#g', '0.00000+3.00000j'),
    (complex(0, 3), '.0f', '0+3j'),
    (complex(0, 3), '#.0f', '0.+3.j'),
    (complex(0, 3), ',f', '0.000000+3.000000j'),
    (complex(0, 3), '08.3f', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(0, 3), '=10', "!ValueError: '=' alignment flag is not allowed in complex format specifier"),
    (complex(0, 3), 'x', "!ValueError: Unknown format code 'x' for object of type 'complex'"),
    (complex(0, 3), 'n', '0+3j'),
    (complex(0, 3), '.3n', '0+3j'),
    (complex(0, 3), 'E', '0.000000E+00+3.000000E+00j'),
    (complex(0, 3), 'G', '0+3j'),
    (complex(0, 3), 'F', '0.000000+3.000000j'),
    (complex(0, 3), '_f', '0.000000+3.000000j'),
    (complex(0, 3), '+g', '+0+3j'),
    (complex(0, 3), '.10', '3j'),
    (complex(0, 3), '.15g', '0+3j'),
    (complex(0, 3), '<+10.1e', '+0.0e+00+3.0e+00j'),
    (complex(0, 3), '010', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(0, 3), 'ZZ', "!ValueError: Invalid format specifier 'ZZ' for object of type 'complex'"),
    (complex(-1.5, -2.25), '', '(-1.5-2.25j)'),
    (complex(-1.5, -2.25), '.3', '(-1.5-2.25j)'),
    (complex(-1.5, -2.25), '10', '(-1.5-2.25j)'),
    (complex(-1.5, -2.25), '.3g', '-1.5-2.25j'),
    (complex(-1.5, -2.25), 'e', '-1.500000e+00-2.250000e+00j'),
    (complex(-1.5, -2.25), '.2e', '-1.50e+00-2.25e+00j'),
    (complex(-1.5, -2.25), 'f', '-1.500000-2.250000j'),
    (complex(-1.5, -2.25), '.1f', '-1.5-2.2j'),
    (complex(-1.5, -2.25), '+', '(-1.5-2.25j)'),
    (complex(-1.5, -2.25), '+.2f', '-1.50-2.25j'),
    (complex(-1.5, -2.25), ' .1f', '-1.5-2.2j'),
    (complex(-1.5, -2.25), 'g', '-1.5-2.25j'),
    (complex(-1.5, -2.25), '10.3f', '-1.500-2.250j'),
    (complex(-1.5, -2.25), '<12', '(-1.5-2.25j)'),
    (complex(-1.5, -2.25), '^12', '(-1.5-2.25j)'),
    (complex(-1.5, -2.25), '*>14.1f', '*****-1.5-2.2j'),
    (complex(-1.5, -2.25), '#g', '-1.50000-2.25000j'),
    (complex(-1.5, -2.25), '.0f', '-2-2j'),
    (complex(-1.5, -2.25), '#.0f', '-2.-2.j'),
    (complex(-1.5, -2.25), ',f', '-1.500000-2.250000j'),
    (complex(-1.5, -2.25), '08.3f', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(-1.5, -2.25), '=10', "!ValueError: '=' alignment flag is not allowed in complex format specifier"),
    (complex(-1.5, -2.25), 'x', "!ValueError: Unknown format code 'x' for object of type 'complex'"),
    (complex(-1.5, -2.25), 'n', '-1.5-2.25j'),
    (complex(-1.5, -2.25), '.3n', '-1.5-2.25j'),
    (complex(-1.5, -2.25), 'E', '-1.500000E+00-2.250000E+00j'),
    (complex(-1.5, -2.25), 'G', '-1.5-2.25j'),
    (complex(-1.5, -2.25), 'F', '-1.500000-2.250000j'),
    (complex(-1.5, -2.25), '_f', '-1.500000-2.250000j'),
    (complex(-1.5, -2.25), '+g', '-1.5-2.25j'),
    (complex(-1.5, -2.25), '.10', '(-1.5-2.25j)'),
    (complex(-1.5, -2.25), '.15g', '-1.5-2.25j'),
    (complex(-1.5, -2.25), '<+10.1e', '-1.5e+00-2.2e+00j'),
    (complex(-1.5, -2.25), '010', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(-1.5, -2.25), 'ZZ', "!ValueError: Invalid format specifier 'ZZ' for object of type 'complex'"),
    (complex(0.0, 0.0), '', '0j'),
    (complex(0.0, 0.0), '.3', '0j'),
    (complex(0.0, 0.0), '10', '        0j'),
    (complex(0.0, 0.0), '.3g', '0+0j'),
    (complex(0.0, 0.0), 'e', '0.000000e+00+0.000000e+00j'),
    (complex(0.0, 0.0), '.2e', '0.00e+00+0.00e+00j'),
    (complex(0.0, 0.0), 'f', '0.000000+0.000000j'),
    (complex(0.0, 0.0), '.1f', '0.0+0.0j'),
    (complex(0.0, 0.0), '+', '+0j'),
    (complex(0.0, 0.0), '+.2f', '+0.00+0.00j'),
    (complex(0.0, 0.0), ' .1f', ' 0.0+0.0j'),
    (complex(0.0, 0.0), 'g', '0+0j'),
    (complex(0.0, 0.0), '10.3f', '0.000+0.000j'),
    (complex(0.0, 0.0), '<12', '0j          '),
    (complex(0.0, 0.0), '^12', '     0j     '),
    (complex(0.0, 0.0), '*>14.1f', '******0.0+0.0j'),
    (complex(0.0, 0.0), '#g', '0.00000+0.00000j'),
    (complex(0.0, 0.0), '.0f', '0+0j'),
    (complex(0.0, 0.0), '#.0f', '0.+0.j'),
    (complex(0.0, 0.0), ',f', '0.000000+0.000000j'),
    (complex(0.0, 0.0), '08.3f', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(0.0, 0.0), '=10', "!ValueError: '=' alignment flag is not allowed in complex format specifier"),
    (complex(0.0, 0.0), 'x', "!ValueError: Unknown format code 'x' for object of type 'complex'"),
    (complex(0.0, 0.0), 'n', '0+0j'),
    (complex(0.0, 0.0), '.3n', '0+0j'),
    (complex(0.0, 0.0), 'E', '0.000000E+00+0.000000E+00j'),
    (complex(0.0, 0.0), 'G', '0+0j'),
    (complex(0.0, 0.0), 'F', '0.000000+0.000000j'),
    (complex(0.0, 0.0), '_f', '0.000000+0.000000j'),
    (complex(0.0, 0.0), '+g', '+0+0j'),
    (complex(0.0, 0.0), '.10', '0j'),
    (complex(0.0, 0.0), '.15g', '0+0j'),
    (complex(0.0, 0.0), '<+10.1e', '+0.0e+00+0.0e+00j'),
    (complex(0.0, 0.0), '010', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(0.0, 0.0), 'ZZ', "!ValueError: Invalid format specifier 'ZZ' for object of type 'complex'"),
    (complex(float('inf'), float('nan')), '', '(inf+nanj)'),
    (complex(float('inf'), float('nan')), '.3', '(inf+nanj)'),
    (complex(float('inf'), float('nan')), '10', '(inf+nanj)'),
    (complex(float('inf'), float('nan')), '.3g', 'inf+nanj'),
    (complex(float('inf'), float('nan')), 'e', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '.2e', 'inf+nanj'),
    (complex(float('inf'), float('nan')), 'f', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '.1f', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '+', '(+inf+nanj)'),
    (complex(float('inf'), float('nan')), '+.2f', '+inf+nanj'),
    (complex(float('inf'), float('nan')), ' .1f', ' inf+nanj'),
    (complex(float('inf'), float('nan')), 'g', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '10.3f', '  inf+nanj'),
    (complex(float('inf'), float('nan')), '<12', '(inf+nanj)  '),
    (complex(float('inf'), float('nan')), '^12', ' (inf+nanj) '),
    (complex(float('inf'), float('nan')), '*>14.1f', '******inf+nanj'),
    (complex(float('inf'), float('nan')), '#g', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '.0f', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '#.0f', 'inf+nanj'),
    (complex(float('inf'), float('nan')), ',f', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '08.3f', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(float('inf'), float('nan')), '=10', "!ValueError: '=' alignment flag is not allowed in complex format specifier"),
    (complex(float('inf'), float('nan')), 'x', "!ValueError: Unknown format code 'x' for object of type 'complex'"),
    (complex(float('inf'), float('nan')), 'n', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '.3n', 'inf+nanj'),
    (complex(float('inf'), float('nan')), 'E', 'INF+NANj'),
    (complex(float('inf'), float('nan')), 'G', 'INF+NANj'),
    (complex(float('inf'), float('nan')), 'F', 'INF+NANj'),
    (complex(float('inf'), float('nan')), '_f', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '+g', '+inf+nanj'),
    (complex(float('inf'), float('nan')), '.10', '(inf+nanj)'),
    (complex(float('inf'), float('nan')), '.15g', 'inf+nanj'),
    (complex(float('inf'), float('nan')), '<+10.1e', '+inf+nanj '),
    (complex(float('inf'), float('nan')), '010', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(float('inf'), float('nan')), 'ZZ', "!ValueError: Invalid format specifier 'ZZ' for object of type 'complex'"),
    (complex(-0.0, 1), '', '(-0+1j)'),
    (complex(-0.0, 1), '.3', '(-0+1j)'),
    (complex(-0.0, 1), '10', '   (-0+1j)'),
    (complex(-0.0, 1), '.3g', '-0+1j'),
    (complex(-0.0, 1), 'e', '-0.000000e+00+1.000000e+00j'),
    (complex(-0.0, 1), '.2e', '-0.00e+00+1.00e+00j'),
    (complex(-0.0, 1), 'f', '-0.000000+1.000000j'),
    (complex(-0.0, 1), '.1f', '-0.0+1.0j'),
    (complex(-0.0, 1), '+', '(-0+1j)'),
    (complex(-0.0, 1), '+.2f', '-0.00+1.00j'),
    (complex(-0.0, 1), ' .1f', '-0.0+1.0j'),
    (complex(-0.0, 1), 'g', '-0+1j'),
    (complex(-0.0, 1), '10.3f', '-0.000+1.000j'),
    (complex(-0.0, 1), '<12', '(-0+1j)     '),
    (complex(-0.0, 1), '^12', '  (-0+1j)   '),
    (complex(-0.0, 1), '*>14.1f', '*****-0.0+1.0j'),
    (complex(-0.0, 1), '#g', '-0.00000+1.00000j'),
    (complex(-0.0, 1), '.0f', '-0+1j'),
    (complex(-0.0, 1), '#.0f', '-0.+1.j'),
    (complex(-0.0, 1), ',f', '-0.000000+1.000000j'),
    (complex(-0.0, 1), '08.3f', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(-0.0, 1), '=10', "!ValueError: '=' alignment flag is not allowed in complex format specifier"),
    (complex(-0.0, 1), 'x', "!ValueError: Unknown format code 'x' for object of type 'complex'"),
    (complex(-0.0, 1), 'n', '-0+1j'),
    (complex(-0.0, 1), '.3n', '-0+1j'),
    (complex(-0.0, 1), 'E', '-0.000000E+00+1.000000E+00j'),
    (complex(-0.0, 1), 'G', '-0+1j'),
    (complex(-0.0, 1), 'F', '-0.000000+1.000000j'),
    (complex(-0.0, 1), '_f', '-0.000000+1.000000j'),
    (complex(-0.0, 1), '+g', '-0+1j'),
    (complex(-0.0, 1), '.10', '(-0+1j)'),
    (complex(-0.0, 1), '.15g', '-0+1j'),
    (complex(-0.0, 1), '<+10.1e', '-0.0e+00+1.0e+00j'),
    (complex(-0.0, 1), '010', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(-0.0, 1), 'ZZ', "!ValueError: Invalid format specifier 'ZZ' for object of type 'complex'"),
    (complex(1e20, 1e-5), '', '(1e+20+1e-05j)'),
    (complex(1e20, 1e-5), '.3', '(1e+20+1e-05j)'),
    (complex(1e20, 1e-5), '10', '(1e+20+1e-05j)'),
    (complex(1e20, 1e-5), '.3g', '1e+20+1e-05j'),
    (complex(1e20, 1e-5), 'e', '1.000000e+20+1.000000e-05j'),
    (complex(1e20, 1e-5), '.2e', '1.00e+20+1.00e-05j'),
    (complex(1e20, 1e-5), 'f', '100000000000000000000.000000+0.000010j'),
    (complex(1e20, 1e-5), '.1f', '100000000000000000000.0+0.0j'),
    (complex(1e20, 1e-5), '+', '(+1e+20+1e-05j)'),
    (complex(1e20, 1e-5), '+.2f', '+100000000000000000000.00+0.00j'),
    (complex(1e20, 1e-5), ' .1f', ' 100000000000000000000.0+0.0j'),
    (complex(1e20, 1e-5), 'g', '1e+20+1e-05j'),
    (complex(1e20, 1e-5), '10.3f', '100000000000000000000.000+0.000j'),
    (complex(1e20, 1e-5), '<12', '(1e+20+1e-05j)'),
    (complex(1e20, 1e-5), '^12', '(1e+20+1e-05j)'),
    (complex(1e20, 1e-5), '*>14.1f', '100000000000000000000.0+0.0j'),
    (complex(1e20, 1e-5), '#g', '1.00000e+20+1.00000e-05j'),
    (complex(1e20, 1e-5), '.0f', '100000000000000000000+0j'),
    (complex(1e20, 1e-5), '#.0f', '100000000000000000000.+0.j'),
    (complex(1e20, 1e-5), ',f', '100,000,000,000,000,000,000.000000+0.000010j'),
    (complex(1e20, 1e-5), '08.3f', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(1e20, 1e-5), '=10', "!ValueError: '=' alignment flag is not allowed in complex format specifier"),
    (complex(1e20, 1e-5), 'x', "!ValueError: Unknown format code 'x' for object of type 'complex'"),
    (complex(1e20, 1e-5), 'n', '1e+20+1e-05j'),
    (complex(1e20, 1e-5), '.3n', '1e+20+1e-05j'),
    (complex(1e20, 1e-5), 'E', '1.000000E+20+1.000000E-05j'),
    (complex(1e20, 1e-5), 'G', '1E+20+1E-05j'),
    (complex(1e20, 1e-5), 'F', '100000000000000000000.000000+0.000010j'),
    (complex(1e20, 1e-5), '_f', '100_000_000_000_000_000_000.000000+0.000010j'),
    (complex(1e20, 1e-5), '+g', '+1e+20+1e-05j'),
    (complex(1e20, 1e-5), '.10', '(1e+20+1e-05j)'),
    (complex(1e20, 1e-5), '.15g', '1e+20+1e-05j'),
    (complex(1e20, 1e-5), '<+10.1e', '+1.0e+20+1.0e-05j'),
    (complex(1e20, 1e-5), '010', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(1e20, 1e-5), 'ZZ', "!ValueError: Invalid format specifier 'ZZ' for object of type 'complex'"),
    (complex(3, 0), '', '(3+0j)'),
    (complex(3, 0), '.3', '(3+0j)'),
    (complex(3, 0), '10', '    (3+0j)'),
    (complex(3, 0), '.3g', '3+0j'),
    (complex(3, 0), 'e', '3.000000e+00+0.000000e+00j'),
    (complex(3, 0), '.2e', '3.00e+00+0.00e+00j'),
    (complex(3, 0), 'f', '3.000000+0.000000j'),
    (complex(3, 0), '.1f', '3.0+0.0j'),
    (complex(3, 0), '+', '(+3+0j)'),
    (complex(3, 0), '+.2f', '+3.00+0.00j'),
    (complex(3, 0), ' .1f', ' 3.0+0.0j'),
    (complex(3, 0), 'g', '3+0j'),
    (complex(3, 0), '10.3f', '3.000+0.000j'),
    (complex(3, 0), '<12', '(3+0j)      '),
    (complex(3, 0), '^12', '   (3+0j)   '),
    (complex(3, 0), '*>14.1f', '******3.0+0.0j'),
    (complex(3, 0), '#g', '3.00000+0.00000j'),
    (complex(3, 0), '.0f', '3+0j'),
    (complex(3, 0), '#.0f', '3.+0.j'),
    (complex(3, 0), ',f', '3.000000+0.000000j'),
    (complex(3, 0), '08.3f', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(3, 0), '=10', "!ValueError: '=' alignment flag is not allowed in complex format specifier"),
    (complex(3, 0), 'x', "!ValueError: Unknown format code 'x' for object of type 'complex'"),
    (complex(3, 0), 'n', '3+0j'),
    (complex(3, 0), '.3n', '3+0j'),
    (complex(3, 0), 'E', '3.000000E+00+0.000000E+00j'),
    (complex(3, 0), 'G', '3+0j'),
    (complex(3, 0), 'F', '3.000000+0.000000j'),
    (complex(3, 0), '_f', '3.000000+0.000000j'),
    (complex(3, 0), '+g', '+3+0j'),
    (complex(3, 0), '.10', '(3+0j)'),
    (complex(3, 0), '.15g', '3+0j'),
    (complex(3, 0), '<+10.1e', '+3.0e+00+0.0e+00j'),
    (complex(3, 0), '010', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(3, 0), 'ZZ', "!ValueError: Invalid format specifier 'ZZ' for object of type 'complex'"),
    (complex(123456.789, 0.5), '', '(123456.789+0.5j)'),
    (complex(123456.789, 0.5), '.3', '(1.23e+05+0.5j)'),
    (complex(123456.789, 0.5), '10', '(123456.789+0.5j)'),
    (complex(123456.789, 0.5), '.3g', '1.23e+05+0.5j'),
    (complex(123456.789, 0.5), 'e', '1.234568e+05+5.000000e-01j'),
    (complex(123456.789, 0.5), '.2e', '1.23e+05+5.00e-01j'),
    (complex(123456.789, 0.5), 'f', '123456.789000+0.500000j'),
    (complex(123456.789, 0.5), '.1f', '123456.8+0.5j'),
    (complex(123456.789, 0.5), '+', '(+123456.789+0.5j)'),
    (complex(123456.789, 0.5), '+.2f', '+123456.79+0.50j'),
    (complex(123456.789, 0.5), ' .1f', ' 123456.8+0.5j'),
    (complex(123456.789, 0.5), 'g', '123457+0.5j'),
    (complex(123456.789, 0.5), '10.3f', '123456.789+0.500j'),
    (complex(123456.789, 0.5), '<12', '(123456.789+0.5j)'),
    (complex(123456.789, 0.5), '^12', '(123456.789+0.5j)'),
    (complex(123456.789, 0.5), '*>14.1f', '*123456.8+0.5j'),
    (complex(123456.789, 0.5), '#g', '123457.+0.500000j'),
    (complex(123456.789, 0.5), '.0f', '123457+0j'),
    (complex(123456.789, 0.5), '#.0f', '123457.+0.j'),
    (complex(123456.789, 0.5), ',f', '123,456.789000+0.500000j'),
    (complex(123456.789, 0.5), '08.3f', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(123456.789, 0.5), '=10', "!ValueError: '=' alignment flag is not allowed in complex format specifier"),
    (complex(123456.789, 0.5), 'x', "!ValueError: Unknown format code 'x' for object of type 'complex'"),
    (complex(123456.789, 0.5), 'n', '123457+0.5j'),
    (complex(123456.789, 0.5), '.3n', '1.23e+05+0.5j'),
    (complex(123456.789, 0.5), 'E', '1.234568E+05+5.000000E-01j'),
    (complex(123456.789, 0.5), 'G', '123457+0.5j'),
    (complex(123456.789, 0.5), 'F', '123456.789000+0.500000j'),
    (complex(123456.789, 0.5), '_f', '123_456.789000+0.500000j'),
    (complex(123456.789, 0.5), '+g', '+123457+0.5j'),
    (complex(123456.789, 0.5), '.10', '(123456.789+0.5j)'),
    (complex(123456.789, 0.5), '.15g', '123456.789+0.5j'),
    (complex(123456.789, 0.5), '<+10.1e', '+1.2e+05+5.0e-01j'),
    (complex(123456.789, 0.5), '010', '!ValueError: Zero padding is not allowed in complex format specifier'),
    (complex(123456.789, 0.5), 'ZZ', "!ValueError: Invalid format specifier 'ZZ' for object of type 'complex'"),
]


bad = 0
for v, spec, want in CF:
    try:
        got = format(v, spec)
    except Exception as e:
        got = "!" + type(e).__name__ + ": " + str(e)
    if got != want:
        bad += 1
        if bad <= 10:
            print("FAIL format(%r, %r): want %r got %r" % (v, spec, want, got))
check("format(complex, spec) for %d cases" % len(CF), bad == 0, "%d differ" % bad)
check("f-string spec", f"{complex(1, 2):.2f}" == "1.00+2.00j" and "{:>10}".format(1j) == "        1j")
check("str.format and %", "%s" % complex(1, -2) == "(1-2j)" and "{!r}".format(1j) == "1j")

# os.path.splitroot (3.12)
check("splitroot, one slash", os.path.splitroot("/a/b") == ("", "/", "a/b"))
check("splitroot, two slashes", os.path.splitroot("//a/b") == ("", "//", "a/b"))
check("splitroot, three slashes", os.path.splitroot("///a/b") == ("", "/", "//a/b"))
check("splitroot, relative", os.path.splitroot("a/b") == ("", "", "a/b"))
check("splitroot, bytes", os.path.splitroot(b"/a") == (b"", b"/", b"a"))
check("splitroot, empty", os.path.splitroot("") == ("", "", ""))

# format codes
check("%x of a float", err(lambda: "%x" % 1.5) == "TypeError: %x format: an integer is required, not float", err(lambda: "%x" % 1.5))
check("%o of a str", err(lambda: "%o" % "a") == "TypeError: %o format: an integer is required, not str")
check("%d of a float is fine", "%d" % 1.9 == "1" and "%i" % -1.9 == "-1")
check("%X of an int", "%X" % 255 == "FF" and "%#x" % 255 == "0xff")

# min / max of nothing
check("min of an empty list", err(lambda: min([])) == "ValueError: min() iterable argument is empty", err(lambda: min([])))
check("max of an empty tuple", err(lambda: max(())) == "ValueError: max() iterable argument is empty")
check("min with a default", min([], default=3) == 3 and max([], default=None) is None)


# a builtin value type's subclass calling object.__init__ with arguments
class S(str):
    def __init__(self, v=0):
        super().__init__(v)


class N(int):
    def __init__(self, v=0):
        super().__init__(v)


class OK(str):
    def __init__(self, v=0):
        super().__init__()


check("str subclass: super().__init__(v)", err(lambda: S("s")) == "TypeError: object.__init__() takes exactly one argument (the instance to initialize)", err(lambda: S("s")))
check("int subclass: super().__init__(v)", err(lambda: N(3)) is not None and "object.__init__()" in err(lambda: N(3)))
check("...with no arguments it is fine", OK("x") == "x")


class T(tuple):
    def __new__(cls, v):
        return super().__new__(cls, v)


check("__new__ passing the value on is fine", T([1, 2]) == (1, 2))

# _collections_abc's types
for n in ("bytes_iterator", "bytearray_iterator", "dict_keyiterator", "dict_valueiterator", "dict_itemiterator", "list_iterator",
          "list_reverseiterator", "range_iterator", "set_iterator", "tuple_iterator", "dict_keys", "dict_values", "dict_items",
          "mappingproxy", "generator", "coroutine", "async_generator", "FunctionType", "zip_iterator", "str_iterator"):
    check("_collections_abc." + n, isinstance(getattr(_collections_abc, n, None), type), n)
check("dict views are those types", type({}.keys()) is _collections_abc.dict_keys and type(iter([])) is _collections_abc.list_iterator)

# eval("{}") - an empty dict display is an expression
check("eval of {}", eval("{}") == {} and eval(" {} ") == {} and eval("{  }") == {} and eval("{'a': 1}") == {"a": 1})
check("compile(.., 'eval') of {}", eval(compile("{}", "<s>", "eval")) == {})

# object's members of builtin types, and a builtin subclass's own fields
class TT(tuple):
    def __init__(s, v=(), n=None):
        s._n = n

    def __new__(cls, v=(), n=None):
        return tuple.__new__(cls, v)

    def __getattribute__(s, a):
        return tuple.__getattribute__(s, a)

    def __getattr__(s, a):
        return "G"


tt = TT((1,), "x")
check("tuple.__getattribute__ sees the instance's fields", tt._n == "x", tt._n)
check("...and its base's methods", tt.count(1) == 1 and len(tt) == 1)
check("tuple.__getattribute__ of a plain tuple", tuple.__getattribute__((1, 2), "count")(2) == 1)


class LL(list):
    pass


ll = LL([1, 2])
check("object.__getattribute__ finds the base's methods", object.__getattribute__(ll, "__len__")() == 2)
check("list.__setattr__ exists", callable(list.__setattr__) and callable(dict.__init__) and callable(int.__sizeof__))

# a one-line def has its own line in a traceback
import traceback


def g_raises():
    raise ValueError("x")


class OneLine:
    def b(self): g_raises()


try:
    OneLine().b()
except ValueError as e:
    lines = [(fs.name, fs.lineno) for fs in traceback.extract_tb(e.__traceback__)]
    check("one-line def frame line", ("b", OneLine.b.__code__.co_firstlineno) in lines, lines)

# an I/O wait is serviced every loop pass
import asyncio


async def fairness():
    got = []

    async def handler(r, w):
        got.append(await r.readline())
        w.close()
    srv = await asyncio.start_server(handler, "127.0.0.1", 0)
    port = srv.sockets[0].getsockname()[1]
    r, w = await asyncio.open_connection("127.0.0.1", port)
    w.write(b"hi\n")
    n = 0
    while not got and n < 200:
        await asyncio.sleep(0)
        n += 1
    w.close()
    srv.close()
    await srv.wait_closed()
    return n, got


iters, got = asyncio.run(fairness())
check("a server handler runs within a few loop passes (CPython: 3)", got == [b"hi\n"] and iters <= 8, iters)

print("Results: %d passed, %d failed" % (passed, failed))
if failed > 0:
    print("=== VM_AUDIT147 FAILED ===")
else:
    print("=== VM_AUDIT147 PASSED ===")
