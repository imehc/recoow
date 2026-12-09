import unittest

from release import check_order, in_app_notes


class ReleaseNotesTests(unittest.TestCase):
    def test_only_changes_and_their_subheadings_are_shown_in_app(self):
        changes = "- 支持设备验证\n\n### 同步\n\n- 支持令牌轮换"
        notes = (f"# Android\n\n版本简介\n\n## 更新内容\n\n{changes}\n\n"
                 "## 安装与更新\n\n- 下载 APK 覆盖安装\n\n## 已知限制\n\n- 系统要求")
        self.assertEqual(in_app_notes(notes), changes)

    def test_first_release_features_and_plain_notes_are_supported(self):
        self.assertEqual(in_app_notes("## 主要功能\n\n- 记录日记\n"), "- 记录日记")
        self.assertEqual(in_app_notes("\n- 修复同步问题\n"), "- 修复同步问题")

    def test_missing_or_empty_changes_hide_the_in_app_section(self):
        for notes in ("## 安装与更新\n\n- 下载 APK", "## 更新内容\n\n## 安装与更新\n\n- 下载 APK"):
            with self.subTest(notes=notes):
                self.assertEqual(in_app_notes(notes), "")


class ReleaseOrderingTests(unittest.TestCase):
    def test_both_display_version_and_install_order_must_increase(self):
        previous = {"packageName": "imehc.recoow", "versionName": "0.6.9", "versionCode": 40}
        check_order(previous, {"versionName": "0.6.10", "versionCode": 41})
        for name, code in (("0.6.9", 41), ("0.6.8", 42), ("0.7.0", 40), ("0.7.0", 1)):
            with self.assertRaises(ValueError):
                check_order(previous, {"versionName": name, "versionCode": code})

    def test_bad_published_metadata_fails_closed(self):
        for previous in ({}, {"packageName": "other", "versionCode": 40},
                         {"packageName": "imehc.recoow", "versionCode": True}):
            with self.assertRaises(ValueError):
                check_order(previous, {"versionName": "0.7.0", "versionCode": 41})


if __name__ == "__main__":
    unittest.main()
