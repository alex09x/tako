#!/usr/bin/env python3
# tako — CI plan: tests
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT
"""scripts/ci_plan.py may skip only what is proved to be tested elsewhere."""
import os
import re
import unittest

import ci_plan

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAIN = {"GITHUB_EVENT_NAME": "push", "GITHUB_REF": "refs/heads/main", "GITHUB_SHA": "abc", "GITHUB_REPOSITORY": "o/r"}
PULL = {"GITHUB_EVENT_NAME": "pull_request", "GITHUB_HEAD_REF": "fix/x", "GITHUB_SHA": "m", "GITHUB_REPOSITORY": "o/r"}
MERGE = "f" * 40


def answers(jobs, sha="abc", tested_tree="files", artifact=f"native-test-build-{MERGE}-1"):
    trees = {"abc": "files", MERGE: tested_tree}

    def get(path):
        if "/jobs" in path:
            return {"jobs": jobs}
        if "/artifacts" in path:
            return {"artifacts": [{"name": "swift-tests-results-1"}, {"name": artifact}]}
        if "/git/commits/" in path:
            return {"tree": {"sha": trees[path.rsplit("/", 1)[1]]}}
        return {"workflow_runs": [{"id": 1, "head_sha": sha, "html_url": "https://run/1"}]}
    return get


def passed(names):
    return [{"name": n, "conclusion": "success"} for n in names]


class PlanTests(unittest.TestCase):
    def test_a_commit_that_passed_its_pull_request_is_not_tested_again(self):
        run, why = ci_plan.plan(MAIN, answers(passed(ci_plan.job_names())))
        self.assertFalse(run)
        self.assertIn("https://run/1", why)

    def test_every_missing_or_unfinished_stage_brings_back_the_full_run(self):
        for name in ci_plan.job_names():
            jobs = passed(ci_plan.job_names() - {name})
            self.assertEqual(ci_plan.plan(MAIN, answers(jobs))[0], True, name)
            jobs.append({"name": name, "conclusion": "skipped"})
            self.assertEqual(ci_plan.plan(MAIN, answers(jobs))[0], True, name)

    def test_a_run_merged_with_other_files_does_not_count(self):
        everything = passed(ci_plan.job_names())
        self.assertEqual(ci_plan.plan(MAIN, answers(everything, tested_tree="with the base's fix"))[0], True)
        self.assertEqual(ci_plan.plan(MAIN, answers(everything, artifact="ui-test-build"))[0], True)
        with open(os.path.join(ROOT, ".github", "workflows", "ci.yml")) as f:
            self.assertIn("artifact_name=native-test-build-%s-%s\\n' \"$source_sha\"", f.read())

    def test_another_commit_or_an_unreadable_answer_brings_back_the_full_run(self):
        def broken(_):
            raise OSError("no network")
        everything = passed(ci_plan.job_names())
        for get in (answers(everything, sha="other"), lambda _: {"workflow_runs": []}, lambda _: {}, broken):
            self.assertEqual(ci_plan.plan(MAIN, get)[0], True)

    def test_everything_else_is_full(self):
        for env in (PULL, {**MAIN, "GITHUB_REF": "refs/tags/v1.0.0"}, {**MAIN, "SOURCE_REF": "abc"},
                    {**PULL, "GITHUB_EVENT_NAME": "workflow_dispatch"}, {**PULL, "GITHUB_HEAD_REF": "release/1.0"}):
            self.assertTrue(ci_plan.plan(env, lambda _: self.fail("asked for runs"))[0])

    def test_the_workflow_has_the_jobs_the_plan_looks_for(self):
        with open(os.path.join(ROOT, ".github", "workflows", "ci.yml")) as f:
            text = f.read()
        names = [" ".join(re.sub(r"\$\{\{.*?\}\}", "#", n).split()) for n in re.findall(r"^    name: (.+)$", text, re.M)]
        for name in ci_plan.OTHER_JOBS:
            self.assertIn(re.sub(r"\d+/", "#/", name) + " (macOS arm64)", names)
        self.assertIn("# # (macOS arm64)", names)


if __name__ == "__main__":
    unittest.main()
