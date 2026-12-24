import importlib.util
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "analyze_r64b", Path(__file__).parents[1] / "ai/analyze_r64b.py"
)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class AnalyzeR64BTests(unittest.TestCase):
    def row(self, mode_fraction, target_fraction):
        return dict(
            reason="TIME",
            planted=False,
            winner="CT",
            shots=0,
            hits=0,
            damage=0,
            kills=0,
            execution_failures=0,
            frame_mean_ms=0.0,
            frame_p95_ms=0.0,
            frame_p99_ms=0.0,
            profile_styles=["balanced"],
            view={key: 0.0 for key in MODULE.VIEW_KEYS},
            view_mode_fraction=mode_fraction,
            view_target_fraction=target_fraction,
        )

    def test_missing_view_keys_count_as_zero_for_all_rows(self):
        rows = [
            self.row({"travel": 1.0}, {"route": 1.0}),
            self.row({"idle": 1.0}, {"flank_left": 1.0}),
        ]
        summary = MODULE._summarize(rows)
        self.assertEqual(summary["view_mode_fraction"], {"idle": 0.5, "travel": 0.5})
        self.assertEqual(
            summary["view_target_fraction"], {"flank_left": 0.5, "route": 0.5}
        )
        self.assertAlmostEqual(sum(summary["view_mode_fraction"].values()), 1.0)
        self.assertAlmostEqual(sum(summary["view_target_fraction"].values()), 1.0)


if __name__ == "__main__":
    unittest.main()
