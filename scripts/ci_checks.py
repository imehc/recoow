"""按现有工作流的路径规则选择平台，并汇总 PR 的必需检查。"""

import argparse
from fnmatch import fnmatchcase
import json
import os
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[1]
PLATFORMS = ("android", "web")


def select_checks(paths, root=ROOT):
    # BaseLoader 保留 YAML 的 on 键，避免 YAML 1.1 将它解析为布尔值。
    import yaml

    selected = {}
    for platform in PLATFORMS:
        workflow = root / ".github" / "workflows" / f"{platform}.yml"
        config = yaml.load(workflow.read_text(), Loader=yaml.BaseLoader)
        patterns = config["on"]["push"]["paths"]
        if not patterns or any(pattern.startswith("!") for pattern in patterns):
            raise ValueError("CI 路径规则必须使用非空的正向模式列表")
        selected[platform] = any(
            fnmatchcase(path, pattern) for path in paths for pattern in patterns
        )
    return selected


def changed_paths(base, head, root=ROOT):
    # 禁用重命名合并，同时保留移出原目录的旧路径，避免漏掉原平台的检查。
    result = subprocess.run(
        ["git", "diff", "--name-only", "--no-renames", "-z", f"{base}...{head}"],
        cwd=root, check=True, capture_output=True,
    )
    return [os.fsdecode(path) for path in result.stdout.split(b"\0") if path]


def check_results(needs):
    changes = needs.get("changes", {})
    if changes.get("result") != "success":
        raise ValueError("无法确认受影响的平台，禁止合并")
    outputs = changes.get("outputs", {})
    for platform in PLATFORMS:
        selected = outputs.get(platform)
        if selected not in ("true", "false"):
            raise ValueError(f"{platform} 缺少有效的检查选择结果")
        expected = "success" if selected == "true" else "skipped"
        actual = needs.get(platform, {}).get("result")
        if actual != expected:
            raise ValueError(f"{platform}: 预期 {expected}，实际 {actual}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("select", "check"))
    args = parser.parse_args()
    if args.command == "check":
        check_results(json.loads(os.environ["CHECK_NEEDS"]))
        print("Required checks passed")
        return

    if os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch":
        selected = dict.fromkeys(PLATFORMS, True)
    else:
        paths = changed_paths(os.environ["BASE_SHA"], os.environ["HEAD_SHA"])
        selected = select_checks(paths)
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        for platform, required in selected.items():
            print(f"{platform}={str(required).lower()}", file=output)
            print(f"{platform}: {'required' if required else 'not affected'}")


if __name__ == "__main__":
    main()
