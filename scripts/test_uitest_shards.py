#!/usr/bin/env python3
# tako — macOS UI test shards: tests
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT
"""scripts/uitest_shards.py: every test class in exactly one shard, and a
shard run that skipped or added a class is refused."""

import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout

import uitest_shards as us


def run(*argv):
    out, err = io.StringIO(), io.StringIO()
    with redirect_stdout(out), redirect_stderr(err):
        code = us.main(list(argv))
    return code, out.getvalue(), err.getvalue()


class UITestShardTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = tmp.name
        self.sources = os.path.join(self.dir, "TakoUITests")
        os.makedirs(self.sources)
        files = {
            "BaseCase.swift": "class BaseCase: XCTestCase {\n    func helper() {}\n}\n",
            "Slow.swift": "final class SlowUITests: BaseCase {\n    func testA() {}\n    func testB() async throws {}\n}\n",
            "Fast.swift": "@MainActor\nfinal class FastUITests: BaseCase {\n    func testC() {}\n}\n",
            "Other.swift": "class OtherTests: XCTestCase {\n    func testD() {}\n}\n",
        }
        for name, text in files.items():
            with open(os.path.join(self.sources, name), "w") as f:
                f.write(text)
        self.durations = os.path.join(self.dir, "durations.json")
        with open(self.durations, "w") as f:
            json.dump({"source": "test", "classes": {"SlowUITests": 300, "FastUITests": 10, "OtherTests": 20}}, f)

    def args(self, *argv):
        return [*argv, "--sources", self.sources, "--durations", self.durations]

    def test_only_classes_that_declare_tests_are_found(self):
        self.assertEqual(us.discover(self.sources), ["FastUITests", "OtherTests", "SlowUITests"])

    def test_tests_behind_attributes_with_arguments_are_found(self):
        with open(os.path.join(self.sources, "Gated.swift"), "w") as f:
            f.write("@available(macOS 26.0, *)\nfinal class GatedUITests: BaseCase {\n"
                    "    @available(macOS 26.0, *) @MainActor\n    override func testOnlyOnNewSystems() {}\n}\n")
        self.assertIn("GatedUITests", us.discover(self.sources))

    def test_a_class_written_on_one_line_is_found(self):
        with open(os.path.join(self.sources, "OneLine.swift"), "w") as f:
            f.write("final class OneLineTests: XCTestCase { func testExample() {} }\n")
        self.assertIn("OneLineTests", us.discover(self.sources))

    def test_checking_an_empty_shard_is_refused(self):
        path = os.path.join(self.dir, "empty.log")
        open(path, "w").close()
        code, _, err = run(*self.args("check", "--shard", "4/4", "--log", path))
        self.assertEqual(code, 2)
        self.assertIn("has no classes", err)

    def test_the_shards_cover_every_class_once_longest_alone(self):
        seen = []
        for i in (1, 2):
            code, out, err = run(*self.args("assign", "--shard", f"{i}/2"))
            self.assertEqual(code, 0, err)
            seen.append([line.removeprefix("-only-testing:TakoUITests/") for line in out.split()])
        self.assertEqual(seen[0], ["SlowUITests"])
        self.assertEqual(sorted(seen[0] + seen[1]), ["FastUITests", "OtherTests", "SlowUITests"])

    def test_a_shard_with_nothing_to_run_is_refused(self):
        code, _, err = run(*self.args("assign", "--shard", "4/4"))
        self.assertEqual(code, 2)
        self.assertIn("has no classes", err)

    def test_tests_in_a_file_with_two_classes_are_refused(self):
        with open(os.path.join(self.sources, "Two.swift"), "w") as f:
            f.write("class A: XCTestCase {\n    func testX() {}\n}\nclass B: XCTestCase {}\n")
        code, _, err = run(*self.args("plan", "--shards", "2"))
        self.assertEqual(code, 2)
        self.assertIn("2 classes", err)

    def check(self, log):
        path = os.path.join(self.dir, "ui.log")
        with open(path, "w") as f:
            f.write(log)
        return run(*self.args("check", "--shard", "2/2", "--log", path))

    def test_a_shard_that_ran_its_classes_passes(self):
        code, out, _ = self.check(
            "Test Case '-[TakoUITests.FastUITests testC]' passed (1.0 seconds).\n"
            "Test Case '-[TakoUITests.OtherTests testD]' skipped (0.1 seconds).\n"
            "Test Case '-[TakoUITests.OtherTests testE]' passed (0.1 seconds).\n")
        self.assertEqual(code, 0, out)

    def test_a_class_that_only_skipped_fails_unless_it_is_allowed_to(self):
        code, out, _ = self.check(
            "Test Case '-[TakoUITests.FastUITests testC]' passed (1.0 seconds).\n"
            "Test Case '-[TakoUITests.OtherTests testD]' skipped (0.1 seconds).\n")
        self.assertEqual(code, 1)
        self.assertIn("OtherTests: every case was skipped", out)
        self.assertEqual(us.check_log(["TakoSetupPermissionRequestUITests"],
                                      "Test Case '-[TakoUITests.TakoSetupPermissionRequestUITests testA]' skipped (0.0 seconds).\n"), [])

    def test_a_missing_or_foreign_class_fails_the_shard(self):
        code, out, _ = self.check(
            "Test Case '-[TakoUITests.FastUITests testC]' passed (1.0 seconds).\n"
            "Test Case '-[TakoUITests.SlowUITests testA]' passed (1.0 seconds).\n")
        self.assertEqual(code, 1)
        self.assertIn("OtherTests: no case ran", out)
        self.assertIn("SlowUITests: ran but was not assigned", out)

    def test_an_unmeasured_class_is_dealt_at_the_median(self):
        with open(os.path.join(self.sources, "New.swift"), "w") as f:
            f.write("final class NewUITests: BaseCase {\n    func testNew() {}\n}\n")
        dealt = []
        for i in (1, 2):
            code, out, err = run(*self.args("assign", "--shard", f"{i}/2"))
            self.assertEqual(code, 0, err)
            dealt += out.split()
        self.assertIn("-only-testing:TakoUITests/NewUITests", dealt)

    def test_every_measured_repository_class_is_still_discovered(self):
        # A class discovery missed would drop out of every shard unnoticed;
        # its measurement shows it. (A new class may wait for one: it is
        # dealt at the median.)
        classes = us.discover()
        self.assertGreater(len(classes), 30)
        self.assertEqual(sorted(set(us.load_durations()) - set(classes)), [], "a measured class was not discovered")


if __name__ == "__main__":
    unittest.main()
