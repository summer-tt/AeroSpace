import unittest

from compare_layout import compare, load


def samples(scenario, values, count=3):
    return [f'AEROSPACE_LAYOUT_SAMPLE,{scenario},{count},{ns}\n' for ns in values]


class LayoutComparison(unittest.TestCase):
    def test_uses_nearest_rank_and_same_window_count(self):
        baseline = load(samples('global', [1] * 100, 10) + samples('global', range(100, 0, -1)))
        candidate = load(['Test Suite started\n'] + samples('single', range(2, 201, 2)))
        rows = list(compare(baseline, candidate))
        self.assertEqual(rows, [
            ('single', 3, 100, 'P50', 50, 100, 50, '100.00'),
            ('single', 3, 100, 'P95', 95, 190, 95, '100.00'),
            ('single', 3, 100, 'P99', 99, 198, 99, '100.00'),
        ])

    def test_missing_or_incomplete_data_fails(self):
        with self.assertRaises(ValueError):
            load(['no measurements'])
        with self.assertRaises(ValueError):
            load(samples('global', [-1]))
        baseline = load(samples('global', [1, 2]))
        with self.assertRaises(ValueError):
            list(compare(baseline, load(samples('single', [1]))))
        with self.assertRaises(ValueError):
            list(compare(baseline, load(samples('single', [1, 2], 10))))
