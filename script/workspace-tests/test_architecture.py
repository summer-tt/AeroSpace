"""Source-level guards for hosts without AppKit. Run Swift tests for behavior."""

from pathlib import Path
import unittest


APP = Path(__file__).resolve().parents[2] / 'Sources' / 'AppBundle'


class WorkspaceArchitecture(unittest.TestCase):
    def test_workspace_parser_registered(self):
        parser = (APP / 'config/parseConfig.swift').read_text()
        self.assertTrue('"workspace"' in parser, 'workspace key not registered')

    def test_layout_does_not_bypass_workspace_gaps(self):
        layout = (APP / 'layout/layoutRecursive.swift').read_text()
        self.assertFalse('config.gaps' in layout, 'layout directly reads global config.gaps')

    def test_window_matcher_does_not_compile_regex_at_execution(self):
        command = (APP / 'command/impl/TestCommand.swift').read_text()
        body = command.split('func run(', 1)[1].split('\n    }', 1)[0]
        self.assertFalse('CaseInsensitiveRegex.new' in body, 'TestCommand.run compiles the regex for each window')

    def test_initial_tiling_invalidates_closed_window_cache_before_relayout(self):
        migration = (APP / 'initialTiling.swift').read_text()
        before, relayout, _ = migration.partition('.relayoutWindow(')
        self.assertTrue(relayout, 'missing native relayout')
        self.assertTrue('resetClosedWindowsCache()' in before, 'closed-window cache not invalidated before migration')

    def test_initial_tiling_has_config_and_executor(self):
        config = (APP / 'config').glob('*.swift')
        self.assertTrue(any('"initial-tiling"' in path.read_text() for path in config),
                        'initial-tiling key not registered')
        self.assertTrue((APP / 'initialTiling.swift').is_file(), 'missing migration executor')


if __name__ == '__main__':
    unittest.main()
