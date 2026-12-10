from pathlib import Path
import subprocess
import tempfile
import unittest

from scripts.ci_checks import changed_paths, check_results, select_checks


class RequiredChecksTests(unittest.TestCase):
    def test_rename_keeps_old_and_new_platform_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*args):
                return subprocess.run(
                    ["git", "-c", "user.name=CI", "-c", "user.email=ci@example.invalid", *args],
                    cwd=root, check=True, capture_output=True, text=True,
                ).stdout.strip()

            git("init")
            (root / "android").mkdir()
            (root / "android/旧 文件.kt").write_text("sample\n")
            git("add", ".")
            git("commit", "-m", "base")
            base = git("rev-parse", "HEAD")
            (root / "web").mkdir()
            git("mv", "android/旧 文件.kt", "web/new file.ts")
            git("commit", "-m", "rename")
            paths = changed_paths(base, git("rev-parse", "HEAD"), root=root)
            self.assertEqual(set(paths), {"android/旧 文件.kt", "web/new file.ts"})
            self.assertEqual(select_checks(paths), {"android": True, "web": True})

    def test_affected_platforms(self):
        for paths, expected in [
            (["README.md"], {"android": False, "web": False}),
            (["android/app/src/main/AndroidManifest.xml"], {"android": True, "web": False}),
            (["web/src/routes/+page.svelte"], {"android": False, "web": True}),
            (["backend/internal/service/sync.go"], {"android": True, "web": True}),
            (["openapi/openapi.yaml"], {"android": True, "web": True}),
            (["ios/recoow/Info.plist"], {"android": True, "web": False}),
            (["scripts/ci_checks.py"], {"android": True, "web": True}),
            ([".github/workflows/required-checks.yml"], {"android": True, "web": True}),
            ([".github/workflows/android.yml"], {"android": True, "web": False}),
            ([".github/workflows/web.yml"], {"android": False, "web": True}),
            (["web/deleted file.ts", "android/new file.kt"], {"android": True, "web": True}),
        ]:
            with self.subTest(paths=paths):
                self.assertEqual(select_checks(paths), expected)

    def results(self, android="true", web="true"):
        return {
            "changes": {
                "result": "success",
                "outputs": {"android": android, "web": web},
            },
            "android": {"result": "success" if android == "true" else "skipped"},
            "web": {"result": "success" if web == "true" else "skipped"},
        }

    def test_success_and_unaffected_platforms(self):
        for android, web in [("true", "true"), ("true", "false"), ("false", "true"), ("false", "false")]:
            with self.subTest(android=android, web=web):
                check_results(self.results(android, web))

    def test_affected_platform_must_succeed(self):
        for platform in ("android", "web"):
            for result in ("failure", "cancelled", "skipped", None):
                with self.subTest(platform=platform, result=result):
                    needs = self.results()
                    needs[platform]["result"] = result
                    with self.assertRaises(ValueError):
                        check_results(needs)

    def test_failed_or_missing_selection_blocks_merge(self):
        for result in ("failure", "cancelled", "skipped", None):
            with self.subTest(result=result):
                needs = self.results("false", "false")
                needs["changes"]["result"] = result
                with self.assertRaises(ValueError):
                    check_results(needs)
        needs = self.results()
        del needs["changes"]["outputs"]["android"]
        with self.assertRaises(ValueError):
            check_results(needs)

    def test_missing_job_blocks_merge(self):
        for platform in ("android", "web"):
            with self.subTest(platform=platform):
                needs = self.results()
                del needs[platform]
                with self.assertRaises(ValueError):
                    check_results(needs)


if __name__ == "__main__":
    unittest.main()
