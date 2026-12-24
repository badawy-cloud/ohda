#!/usr/bin/env python3
import unittest

from check_patchable import classify


class PatchGuardTest(unittest.TestCase):
    def test_dart_only_is_patchable(self):
        result = classify(["lib/screens.dart", "test/updates_test.dart", "README.md"])
        self.assertTrue(result["patchable"])

    def test_native_blocks_patch(self):
        result = classify(["lib/screens.dart", "android/app/src/main/AndroidManifest.xml"])
        self.assertFalse(result["patchable"])
        self.assertEqual(result["reason"], "native_assets_or_dependencies_changed")

    def test_assets_block_patch(self):
        result = classify(["lib/main.dart", "assets/logo.png"])
        self.assertFalse(result["patchable"])

    def test_dependencies_block_patch(self):
        result = classify(["lib/main.dart", "pubspec.lock"])
        self.assertFalse(result["patchable"])

    def test_no_dart_no_patch(self):
        result = classify(["docs/ARCHITECTURE.md", "supabase/ohda-all.sql"])
        self.assertFalse(result["patchable"])
        self.assertEqual(result["reason"], "no_dart_changes")


if __name__ == "__main__":
    unittest.main()
