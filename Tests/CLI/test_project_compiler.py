import unittest

from project_check import swift_compiler_version as scv

class SwiftVersionTests(unittest.TestCase):
    def test_valid(self):
        self.assertEqual(scv('swift-driver version: 1.125.4 Apple Swift version 6.2.1 (swiftlang-6.2.1.4.8 clang-1700.4.4.1)'), '6.2.1')
        self.assertEqual(scv('swift-driver version: 1.1\nApple Swift version 6.2.1 (swiftlang-1 clang-2)\nTarget: arm64'), '6.2.1')
        self.assertEqual(scv('Apple Swift version 6.0'), '6.0')
        self.assertEqual(scv('Swift version 6.1.3 (swift-6.1.3-RELEASE)'), '6.1.3')

    def test_rejected(self):
        for s in ['', 'swift-driver version: 1.125.4', 'Apple Swift version 6.0-dev',
                  'Swift version 6.1 (swift-6.1-beta)', 'Swift version 6.1.3 (swift-6.1.2-RELEASE)',
                  'Swift version 6.0\nSwift version 6.1', 'Swift version abc', 'Swift version 6.' + '1' * 5000]:
            self.assertEqual(scv(s), '')
