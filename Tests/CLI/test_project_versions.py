import unittest

from project_versions import compare, ranges


def v(*parts):
    return tuple(parts) + (0,) * (4 - len(parts))


class NodeHyphenTests(unittest.TestCase):
    def test_partial_upper_bound_is_inclusive_of_whole_series(self):
        self.assertEqual(ranges('18 - 20', 'node'), [(v(18), v(21))])
        for current, expected in [('17.9.9', 'different'), ('18', 'ready'), ('20.99.1', 'ready'), ('21.0.0', 'different')]:
            self.assertEqual(compare(current, ['18 - 20'], 'node'), expected, current)

    def test_full_versions_boundaries(self):
        self.assertEqual(ranges('18.2.1 - 20.1.3', 'node'), [(v(18, 2, 1), v(20, 1, 3, 1))])
        cases = [('18.2.0', 'different'), ('18.2.1', 'ready'), ('20.1.3', 'ready'), ('20.1.4', 'different')]
        for current, expected in cases:
            self.assertEqual(compare(current, ['18.2.1 - 20.1.3'], 'node'), expected, current)

    def test_mixed_partial_bounds(self):
        self.assertEqual(ranges('18.2 - 20.1', 'node'), [(v(18, 2), v(20, 2))])
        self.assertEqual(ranges('v18 - v20.1.3', 'node'), [(v(18), v(20, 1, 3, 1))])

    def test_reversed_range_is_empty_and_conflicts(self):
        self.assertEqual(ranges('20 - 18', 'node'), [])
        self.assertEqual(compare('19.0.0', ['20 - 18'], 'node'), 'conflict')

    def test_single_point_range(self):
        self.assertEqual(compare('18.2.1', ['18.2.1 - 18.2.1'], 'node'), 'ready')
        self.assertEqual(compare('18.2.2', ['18.2.1 - 18.2.1'], 'node'), 'different')

    def test_union_with_or(self):
        self.assertEqual(compare('22.1.0', ['18 - 20 || 22'], 'node'), 'ready')
        self.assertEqual(compare('21.0.0', ['18 - 20 || 22'], 'node'), 'different')

    def test_invalid_or_unsupported_syntax_is_never_ready(self):
        for text in ['18-20', '18 -20', '18- 20', '18 - ', '- 20', '18 - 20 - 22', '18 - x', '18.x - 20',
                     '18 - 20.1.2.3', '18.0.0-beta - 20', '18 - 20.0.0-rc.1', '18 - 20 <19',
                     '18 - 20 ||', '>=18, <20', '18.2.3.x', '>=1.2.3+b']:
            self.assertIsNone(ranges(text, 'node'), text)
            self.assertEqual(compare('19.0.0', [text], 'node'), 'unknown', text)

    def test_leading_zero_and_four_part_versions_never_ready(self):
        for text in ['018', '18.02', '018 - 20', '18 - 020', '>=018', '^18.00.1']:
            self.assertIsNone(ranges(text, 'node'), text)
            self.assertEqual(compare('18.0.0', [text], 'node'), 'unknown', text)
        self.assertEqual(compare('18.0.0.1', ['18'], 'node'), 'unknown')
        self.assertEqual(compare('018.0.0', ['18'], 'node'), 'unknown')
        self.assertEqual(compare('18.0.1', ['18.0.0.1'], 'node'), 'unknown')
        self.assertEqual(compare('18.0.1', ['18'], 'node'), 'ready')

    def test_existing_node_operators_preserved(self):
        self.assertEqual(ranges('^1.2.3', 'node'), [(v(1, 2, 3), v(2))])
        self.assertEqual(ranges('~1.2', 'node'), [(v(1, 2), v(1, 3))])
        self.assertEqual(ranges('>=18 <21', 'node'), [(v(18), v(21))])
        self.assertEqual(ranges('>18', 'node'), [(v(19), v(100000))])


class PythonPep440Tests(unittest.TestCase):
    def test_compatible_release(self):
        self.assertEqual(ranges('~=3.9', 'python'), [(v(3, 9), v(4))])
        self.assertEqual(ranges('~=3.9.2', 'python'), [(v(3, 9, 2), v(3, 10))])
        self.assertEqual(compare('3.12.1', ['~=3.9'], 'python'), 'ready')
        self.assertEqual(compare('4.0', ['~=3.9'], 'python'), 'different')
        self.assertEqual(compare('3.8.9', ['~=3.9'], 'python'), 'different')
        self.assertEqual(compare('3.9.9', ['~=3.9.2'], 'python'), 'ready')
        self.assertEqual(compare('3.10.0', ['~=3.9.2'], 'python'), 'different')
        self.assertEqual(compare('3.9.1', ['~=3.9.2'], 'python'), 'different')

    def test_compatible_release_needs_two_components(self):
        self.assertIsNone(ranges('~=3', 'python'))
        self.assertEqual(compare('3.9.0', ['~=3'], 'python'), 'unknown')

    def test_exclusion_exact_and_wildcard(self):
        self.assertEqual(compare('3.9.1', ['>=3.8, !=3.9.*'], 'python'), 'different')
        self.assertEqual(compare('3.10.1', ['>=3.8, !=3.9.*'], 'python'), 'ready')
        self.assertEqual(compare('3.9.0', ['>=3.8,!=3.9.0'], 'python'), 'different')
        self.assertEqual(compare('3.9.1', ['>=3.8,!=3.9.0'], 'python'), 'ready')
        # PEP 440 zero padding: !=3.9 excludes only 3.9.0
        self.assertEqual(compare('3.9.0', ['>=3.8,!=3.9'], 'python'), 'different')
        self.assertEqual(compare('3.9.1', ['>=3.8,!=3.9'], 'python'), 'ready')

    def test_wildcard_equality(self):
        self.assertEqual(compare('3.9.18', ['==3.9.*'], 'python'), 'ready')
        self.assertEqual(compare('3.10.0', ['==3.9.*'], 'python'), 'different')

    def test_inclusive_upper_and_exclusive_lower(self):
        self.assertEqual(compare('3.9.1', ['<=3.9'], 'python'), 'different')
        self.assertEqual(compare('3.9.0', ['<=3.9'], 'python'), 'ready')
        self.assertEqual(compare('3.9.0', ['>3.9'], 'python'), 'different')
        self.assertEqual(compare('3.9.1', ['>3.9'], 'python'), 'ready')

    def test_boundaries_of_typical_requires_python(self):
        for current, expected in [('3.7.9', 'different'), ('3.8.0', 'ready'), ('3.12.5', 'ready'), ('4.0.0', 'different')]:
            self.assertEqual(compare(current, ['>=3.8, <4'], 'python'), expected, current)

    def test_unsupported_python_syntax_is_never_ready(self):
        for text in ['>=3.8 <4', '>=3.8,', '>=3.8, 3.9', '3.9, >=3.8', '3.9,3.10', '3.9 3.10', '3.9.*', '3.9.x',
                     '==3.9.x', '!=3.9.X', '==03.9', 'v3.9', '3.9+local', '>=3.8, ', ',>=3.8', '>=3.8,,<4', '~=3.9.*', '>=3.9.*', '===3.9', '>=3.9rc1',
                     '==3.9.0+local', '>=3.8 || <3', '^3.9', '~3.9', '=3.9', '>=3.8; python_version>"3"',
                     '>=3.8, temurin-17', '>=3.a']:
            self.assertIsNone(ranges(text, 'python'), text)
            self.assertEqual(compare('3.9.0', [text], 'python'), 'unknown', text)

    def test_bare_pin_file_version_covers_its_own_depth(self):
        # .python-version / .tool-versions / mise values
        self.assertEqual(ranges('3.11', 'python'), [(v(3, 11), v(3, 12))])
        self.assertEqual(ranges('3', 'python'), [(v(3), v(4))])
        self.assertEqual(ranges('3.11.4', 'python'), [(v(3, 11, 4), v(3, 11, 5))])
        for current, expected in [('3.10.9', 'different'), ('3.11.0', 'ready'), ('3.11.12', 'ready'), ('3.12.0', 'different')]:
            self.assertEqual(compare(current, ['3.11'], 'python'), expected, current)
        self.assertEqual(compare('3.11.4', ['3.11.4'], 'python'), 'ready')
        self.assertEqual(compare('3.11.5', ['3.11.4'], 'python'), 'different')
        self.assertEqual(compare('3.12.1', ['3.12', '>=3.10,<3.13'], 'python'), 'ready')
        self.assertEqual(compare('3.12.1', ['3.12', '3.11'], 'python'), 'conflict')
        self.assertEqual(compare('3.12.1', ['3.12', '>=3.13'], 'python'), 'conflict')

    def test_python_current_with_leading_zero_or_vendor_is_unknown(self):
        self.assertEqual(compare('3.011.0', ['>=3.8'], 'python'), 'unknown')
        self.assertEqual(compare('zulu-3.11', ['3.11'], 'python'), 'unknown')

    def test_hyphen_is_not_python_syntax(self):
        self.assertIsNone(ranges('3.8 - 3.10', 'python'))


class MultiModuleTests(unittest.TestCase):
    def test_intersection_ready(self):
        self.assertEqual(compare('19.5.0', ['18 - 20', '>=19 <22'], 'node'), 'ready')
        self.assertEqual(compare('18.5.0', ['18 - 20', '>=19 <22'], 'node'), 'different')
        self.assertEqual(compare('21.0.0', ['18 - 20', '>=19 <22'], 'node'), 'different')

    def test_disjoint_modules_conflict(self):
        self.assertEqual(compare('19.0.0', ['14 - 16', '18 - 20'], 'node'), 'conflict')
        self.assertEqual(compare('3.9.0', ['<3.8', '>=3.9'], 'python'), 'conflict')

    def test_touching_half_open_ranges_conflict(self):
        # 18 - 19 is [18,20); >=20 starts exactly at the end
        self.assertEqual(compare('20.0.0', ['18 - 19', '>=20'], 'node'), 'conflict')
        # inclusive 18.0.0 - 18.0.0 and >18.0.0 do not overlap
        self.assertEqual(compare('18.0.0', ['18.0.0 - 18.0.0', '>18.0.0'], 'node'), 'conflict')
        # a single shared point is not empty
        self.assertEqual(compare('18.0.0', ['18.0.0 - 18.0.0', '>=18.0.0'], 'node'), 'ready')

    def test_python_compatible_and_exclusion_intersection(self):
        self.assertEqual(compare('3.10.2', ['~=3.9', '!=3.9.*'], 'python'), 'ready')
        self.assertEqual(compare('3.9.2', ['~=3.9', '!=3.9.*'], 'python'), 'different')
        self.assertEqual(compare('3.9.2', ['~=3.9.2', '!=3.9.*'], 'python'), 'conflict')

    def test_unsupported_module_prevents_ready_but_conflict_still_detected(self):
        self.assertEqual(compare('19.0.0', ['18 - 20', '>=18.0.0-beta'], 'node'), 'unknown')
        self.assertEqual(compare('19.0.0', ['14 - 16', '18 - 20', '>=18.0.0-beta'], 'node'), 'conflict')
        self.assertEqual(compare('17.0.0', ['18 - 20', 'bogus'], 'node'), 'different')

    def test_unparseable_current_is_unknown(self):
        self.assertEqual(compare('18.0.0-beta', ['18 - 20'], 'node'), 'unknown')
        self.assertEqual(compare('3.9rc1', ['>=3.8'], 'python'), 'unknown')


class JavaContractTests(unittest.TestCase):
    def test_java_unchanged(self):
        self.assertEqual(compare('17.0.2', ['17'], 'java'), 'ready')
        self.assertEqual(compare('18.0.0', ['17'], 'java'), 'different')
        self.assertEqual(compare('temurin-17.0.2', ['temurin-17'], 'java'), 'ready')
        self.assertEqual(compare('zulu-17.0.2', ['temurin-17'], 'java'), 'different')
        self.assertEqual(compare('17.0.2', ['temurin-17'], 'java'), 'unknown')
        self.assertEqual(compare('temurin-17', ['temurin-17', 'zulu-17'], 'java'), 'conflict')
        self.assertEqual(compare('17.0.2', ['>=17', '<21'], 'java'), 'ready')
        self.assertEqual(compare('21.0.1', ['>=17, <21'], 'java'), 'different')
        self.assertEqual(compare('17', ['>=21', '<17'], 'java'), 'conflict')

    def test_java_vendor_is_enforced_inside_operators(self):
        self.assertEqual(compare('zulu-17.0.2', ['>=temurin-17'], 'java'), 'different')
        self.assertEqual(compare('temurin-17.0.2', ['>=temurin-17, <21'], 'java'), 'ready')
        self.assertEqual(compare('zulu-17', ['temurin-17'], 'java'), 'different')
        self.assertEqual(compare('17', ['>=zulu-17', '>=temurin-17'], 'java'), 'conflict')
        self.assertEqual(compare('17.0.1', ['>=temurin-17'], 'java'), 'unknown')
        self.assertEqual(compare('temurin-17', ['17'], 'java'), 'ready')

    def test_java_mise_build_pin(self):
        pin = 'temurin-21.0.13.1+2.0.LTS'
        self.assertEqual(compare(pin, ['21',pin], 'java'), 'ready')
        self.assertEqual(compare('zulu-21.0.13.1+2.0.LTS', [pin], 'java'), 'different')
        self.assertEqual(compare('temurin-21.0.13.1', [pin], 'java'), 'unknown')
        other = 'temurin-21.0.13.1+3.0.LTS'
        self.assertEqual(compare(other, [pin], 'java'), 'different')
        self.assertEqual(compare(pin, [pin,other], 'java'), 'conflict')
        self.assertEqual(compare('temurin-17.0.12+8', ['temurin-17.0.12+7'], 'java'), 'different')
        for invalid in (pin+'X', pin+'.x', '>=21+2', '21+2..LTS', '21+LTS'):
            self.assertIsNone(ranges(invalid,'java'), invalid)
            self.assertEqual(compare(pin,[invalid],'java'), 'unknown')
        for ecosystem in ('node','python','go',''):
            self.assertIsNone(ranges('21+2.0.LTS',ecosystem))
            self.assertEqual(compare('21+2.0.LTS',['21'],ecosystem),'unknown')


if __name__ == '__main__':
    unittest.main()
