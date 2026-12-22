import unittest
import measure_preview as metrics


class Measurements(unittest.TestCase):
    def test_units(self):
        self.assertEqual(metrics.seconds("1:02:03.50"), 3723.5)
        self.assertEqual(metrics.mib("1.5G+"), 1536)
        self.assertEqual(metrics.mib("1024K-"), 1)
        with self.assertRaises(ValueError):
            metrics.mib("N/A")

    def test_limits(self):
        start = ("1", 0, 0, 180, 90)
        self.assertTrue(metrics.summarize([start, ("1", 10, .05, 180, 150)])["within_budget"])
        self.assertFalse(metrics.summarize([start, ("1", 10, .10, 180, 90)])["within_budget"])
        self.assertFalse(metrics.summarize([start, ("1", 10, .01, 180, 151)])["within_budget"])
        with self.assertRaises(ValueError):
            metrics.summarize([start, ("2", 10, .05, 180, 90)])
