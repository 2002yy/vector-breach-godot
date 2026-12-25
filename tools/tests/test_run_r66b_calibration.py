import importlib.util
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "run_r66b_calibration",
    Path(__file__).parents[1] / "ai/run_r66b_calibration.py",
)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class RunR66BCalibrationTests(unittest.TestCase):
    def test_cell_counts_and_unique_names(self):
        all_cells = MODULE.build_cells({"difficulty", "personality", "decision"})
        self.assertEqual(len(MODULE.build_cells({"difficulty"})), 27)
        self.assertEqual(len(MODULE.build_cells({"personality"})), 16)
        self.assertEqual(len(MODULE.build_cells({"decision"})), 12)
        self.assertEqual(len(all_cells), 55)
        names = [cell["name"] for cell in all_cells]
        self.assertEqual(len(set(names)), len(names))
        stages = {cell["stage"] for cell in all_cells}
        self.assertEqual(stages, {"difficulty", "personality", "decision"})

    def test_cells_cover_required_axes(self):
        difficulty = MODULE.build_cells({"difficulty"})
        self.assertEqual(
            {cell["difficulty"] for cell in difficulty},
            {"easy", "normal", "hard"},
        )
        self.assertEqual({cell["seed"] for cell in difficulty}, {1, 2, 3})
        self.assertEqual(
            {cell["level"] for cell in difficulty},
            {"inferno-classic-local", "mirage-classic-local", "dustline-depths"},
        )
        self.assertTrue(all(cell["decision"] == "decision_on" for cell in difficulty))
        self.assertTrue(all(cell["personality_mode"] == "mixed" for cell in difficulty))
        personality = MODULE.build_cells({"personality"})
        self.assertEqual(
            {(cell["personality_mode"], cell["personality"]) for cell in personality},
            {
                ("fixed", "assault"),
                ("fixed", "cautious"),
                ("fixed", "cooperative"),
                ("off", "assault"),
            },
        )
        self.assertTrue(all(cell["difficulty"] == "normal" for cell in personality))
        decision = MODULE.build_cells({"decision"})
        self.assertTrue(all(cell["decision"] == "decision_off" for cell in decision))
        self.assertEqual({cell["difficulty"] for cell in decision}, {"easy", "normal"})

    def test_probe_args_match_positional_contract(self):
        cell = MODULE.build_cells({"difficulty"})[0]
        args = MODULE.probe_args(cell, Path("out.json"), 1)
        self.assertEqual(len(args), 13)
        self.assertEqual(
            args,
            [
                "out.json",
                cell["level"],
                "t_on",
                "ct_on",
                "1",
                "1",
                "decision_on",
                cell["difficulty"],
                "mixed",
                "assault",
                "",
                "improved",
                "off",
            ],
        )


if __name__ == "__main__":
    unittest.main()
