"""Compare stdout captures from WorkspaceLayoutPerformanceTest.

Run on the same machine and Release build settings. For the untouched app
baseline, overlay only TestWindow.swift and WorkspaceLayoutPerformanceTest.swift
in the test target and enable AEROSPACE_LAYOUT_BASELINE=1 for that run only.
Enable AEROSPACE_LAYOUT_BENCHMARK=1 for both runs. Redirect stdout of
swift test -c release --filter WorkspaceLayoutPerformanceTest to separate logs.
Run python3 script/workspace-tests/compare_layout.py baseline.log candidate.log.
Positive deltas indicate slower in-process layout, not on-screen latency.
"""

import argparse
from collections import defaultdict
import csv
import sys


def load(lines):
    groups = defaultdict(list)
    for line in lines:
        if not line.startswith('AEROSPACE_LAYOUT_SAMPLE,'):
            continue
        _, scenario, count, ns = line.strip().split(',')
        if int(ns) < 0 or int(count) <= 0 or not scenario:
            raise ValueError(f'Invalid layout sample: {line.strip()}')
        groups[scenario, int(count)].append(int(ns))
    if not groups:
        raise ValueError('No AEROSPACE_LAYOUT_SAMPLE records')
    return {key: sorted(values) for key, values in groups.items()}


def compare(baseline, candidate):
    for (scenario, count), values in sorted(candidate.items()):
        reference = baseline.get(('global', count))
        if not reference or len(reference) != len(values):
            raise ValueError(f'Missing or unequal reference sample count for {scenario} with {count} windows')
        for percentile in (50, 95, 99):
            index = (len(values) * percentile + 99) // 100 - 1
            before, after = reference[index], values[index]
            delta = after - before
            change = f'{100 * delta / before:.2f}' if before else 'n/a'
            yield scenario, count, len(values), f'P{percentile}', before, after, delta, change


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('baseline')
    parser.add_argument('candidate')
    args = parser.parse_args()
    try:
        with open(args.baseline) as baseline, open(args.candidate) as candidate:
            rows = list(compare(load(baseline), load(candidate)))
    except (OSError, ValueError) as error:
        parser.error(str(error))
    writer = csv.writer(sys.stdout)
    writer.writerow(['scenario', 'windows', 'samples', 'percentile', 'baseline_ns', 'candidate_ns', 'delta_ns', 'delta_pct'])
    writer.writerows(rows)
