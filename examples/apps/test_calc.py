import math
import unittest
from unittest import mock

import calc_lib
from calc_lib import CalcError, History, evaluate, tokenize


class TokenizeTests(unittest.TestCase):
    def test_kinds(self):
        self.assertEqual([t.kind for t in tokenize("1+x*(2)")], ["num", "op", "name", "op", "op", "num", "op", "end"])

    def test_bad_character(self):
        with self.assertRaises(CalcError) as cm:
            tokenize("1 $ 2")
        self.assertIn("bad character '$'", str(cm.exception))

    def test_positions(self):
        self.assertEqual([t.pos for t in tokenize("12 + 345")][:3], [0, 3, 5])


class EvaluateTests(unittest.TestCase):
    CASES = [("1+2*3", 7), ("(1+2)*3", 9), ("2**3**2", 512), ("-2**2", -4), ("10/4", 2.5), ("10%4", 2),
             ("2^10", 1024), ("--3", 3), ("1e2+1", 101.0), ("sqrt(16)+abs(-2)", 6.0), ("max(1, 5, 3)", 5),
             ("min(4,2)", 2), (" 7 ", 7)]

    def test_table(self):
        for src, want in self.CASES:
            with self.subTest(src=src):
                self.assertEqual(evaluate(src), want)

    def test_constants_and_env(self):
        self.assertAlmostEqual(evaluate("pi*2"), 2 * math.pi)
        self.assertEqual(evaluate("x*y", {"x": 6, "y": 7}), 42)

    def test_errors(self):
        for src, frag in [("1/0", "division by zero"), ("1+", "unexpected 'end'"), ("(1", r"expected \)"),
                          ("foo", "unknown name foo"), ("bar(1)", "unknown function bar"), ("1 2", "expected end")]:
            with self.subTest(src=src):
                with self.assertRaisesRegex(CalcError, frag):
                    evaluate(src)

    def test_float_precision(self):
        self.assertAlmostEqual(evaluate("0.1+0.2"), 0.3, places=12)
        self.assertNotEqual(evaluate("0.1+0.2"), 0.3)

    @unittest.skipIf(False, "never skipped")
    def test_deep_nesting(self):
        self.assertEqual(evaluate("(" * 50 + "1" + ")" * 50), 1)

    @unittest.expectedFailure
    def test_known_gap_implicit_multiplication(self):
        self.assertEqual(evaluate("2(3)"), 6)

    @unittest.skip("demonstrates skipping")
    def test_skipped(self):
        self.fail("must not run")


class HistoryTests(unittest.TestCase):
    def setUp(self):
        self.clock = mock.Mock(side_effect=[100.0, 200.0, 300.0])
        self.store = mock.MagicMock()
        self.h = History(clock=self.clock, store=self.store)

    def test_ans_chains(self):
        self.assertEqual(self.h.run("2+3"), 5)
        self.assertEqual(self.h.run("ans*10"), 50)
        self.assertEqual([i[2] for i in self.h.items], [100.0, 200.0])

    def test_store_called_with_results(self):
        self.h.run("1+1")
        self.h.run("ans+1")
        self.store.save.assert_has_calls([mock.call("1+1", 2), mock.call("ans+1", 3)])
        self.assertEqual(self.store.save.call_count, 2)

    def test_failed_run_does_not_store(self):
        with self.assertRaises(CalcError):
            self.h.run("1/0")
        self.store.save.assert_not_called()
        self.clock.assert_not_called()

    def test_clock_exhausted(self):
        for _ in range(3):
            self.h.run("1")
        with self.assertRaises(StopIteration):
            self.h.run("1")

    def test_patch_module_function(self):
        with mock.patch.object(calc_lib, "evaluate", return_value=99) as ev:
            self.assertEqual(History(clock=lambda: 0).run("anything"), 99)
        ev.assert_called_once()
        self.assertEqual(calc_lib.evaluate("1+1"), 2)

    @mock.patch("calc_lib.FUNCS", {"twice": lambda x: 2 * x})
    def test_patched_dict(self):
        self.assertEqual(evaluate("twice(21)"), 42)
        with self.assertRaises(CalcError):
            evaluate("sqrt(4)")


class CleanupTests(unittest.TestCase):
    events = []

    @classmethod
    def setUpClass(cls):
        cls.events.append("class-up")
        cls.addClassCleanup(cls.events.append, "class-cleanup")

    def test_order(self):
        self.addCleanup(self.events.append, "cleanup-1")
        self.addCleanup(self.events.append, "cleanup-2")
        self.assertEqual(self.events, ["class-up"])

    def test_assert_variety(self):
        self.assertCountEqual([3, 1, 2], [1, 2, 3])
        self.assertIsInstance(evaluate("1"), int)
        self.assertDictEqual({"a": 1}, {"a": 1})
        self.assertLessEqual(evaluate("2"), 2)
        self.assertRegex(repr(tokenize("1")[0]), r"Tok\(kind='num'")
        with self.assertLogs("calc", level="INFO") as lg:
            import logging
            logging.getLogger("calc").info("hello %s", "log")
        self.assertEqual(lg.output, ["INFO:calc:hello log"])


if __name__ == "__main__":
    unittest.main()
