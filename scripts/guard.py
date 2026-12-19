#!/usr/bin/env python3
"""Code-structure guard: size, god-files, duplicates, headers.

Never modifies files. Config: guard.json. See docs/ARCHITECTURE.md.
"""

import argparse
import datetime
import fnmatch
import json
import sys
from pathlib import Path

CODE_EXTENSIONS = {
    ".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".php", ".py", ".sh",
    ".bash", ".kt", ".kts", ".java", ".rb", ".go", ".rs", ".vue", ".css",
    ".scss", ".html",
}
DEFAULT_IGNORE = [
    "node_modules/**", "vendor/**", ".git/**", "dist/**", "build/**",
    "coverage/**", "**/*.min.js", "**/*.min.css", "**/*.map",
    "package-lock.json", "composer.lock", "*.lock",
]
DEFAULTS = {
    "warn_lines": 250,
    "fail_lines": 400,
    "god_function_limit": 25,
    "god_route_limit": 15,
    "god_sql_limit": 20,
    "duplicate_window": 8,
    "duplicate_fail_blocks": 5,
    "duplicate_report_top": 10,
    "todo_limit": None,
    "header_warn_lines": 10,
    "ignore": [],
    "allowlist": [],
}

sys.path.insert(0, str(Path(__file__).resolve().parent))
from guard_checks import (  # noqa: E402
    TODO_RE, check_allowlist, find_duplicates, god_signals,
    header_block_lines)


def load_config(root: Path, config_path: Path | None) -> dict:
    """Load guard.json (explicit path or repo root), merged over defaults."""
    cfg = dict(DEFAULTS)
    path = config_path or (root / "guard.json")
    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise ValueError(f"cannot parse {path}: {exc}") from exc
        if not isinstance(data, dict):
            raise ValueError(f"{path} must contain a JSON object")
        unknown = set(data) - set(DEFAULTS)
        if unknown:
            raise ValueError(f"unknown guard.json keys: {sorted(unknown)}")
        cfg.update(data)
    elif config_path is not None:
        raise ValueError(f"config file not found: {config_path}")
    return cfg


IGNORE_SEGMENTS = {"node_modules", "vendor", ".git", "dist", "build",
                   "coverage", "__pycache__", ".venv"}


def is_ignored(rel: str, patterns: list[str]) -> bool:
    if IGNORE_SEGMENTS & set(rel.split("/")):
        return True
    return any(
        fnmatch.fnmatch(rel, pat) or fnmatch.fnmatch(rel, pat.lstrip("/"))
        or fnmatch.fnmatch(rel, "**/" + pat)
        or rel.startswith(pat.rstrip("*").rstrip("/") + "/")
        for pat in patterns
    )


def iter_code_files(root: Path, ignore: list[str]):
    patterns = DEFAULT_IGNORE + ignore
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in CODE_EXTENSIONS:
            continue
        rel = path.relative_to(root).as_posix()
        if is_ignored(rel, patterns):
            continue
        yield path, rel


def run(root: Path, cfg: dict, today: datetime.date | None = None) -> dict:
    today = today or datetime.date.today()
    allowed, failures = check_allowlist(cfg, today)
    warnings: list[str] = []
    file_lines: dict[str, list[str]] = {}
    todo_total = 0
    checked = 0

    for path, rel in iter_code_files(root, cfg["ignore"]):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        checked += 1
        lines = text.splitlines()
        file_lines[rel] = lines
        todo_total += len(TODO_RE.findall(text))
        header = header_block_lines(lines)
        if header > cfg["header_warn_lines"]:
            warnings.append(
                f"{rel}: header block {header} lines "
                f"(warn above {cfg['header_warn_lines']}; docs/ is "
                "authoritative, headers state purpose/invariant/docs)")
        if rel in allowed:
            continue
        count = len(lines)
        signals = god_signals(text, cfg)
        if count > cfg["fail_lines"]:
            failures.append(
                f"{rel}: {count} lines (limit {cfg['fail_lines']})"
                + (f" — god-file signals: {', '.join(signals)}"
                   if signals else ""))
        elif count > cfg["warn_lines"]:
            warnings.append(
                f"{rel}: {count} lines (warn above {cfg['warn_lines']})"
                + (f" — god-file signals: {', '.join(signals)}"
                   if signals else ""))
        elif len(signals) >= 2:
            failures.append(
                f"{rel}: god-file signals: {', '.join(signals)} "
                f"({count} lines)")
        elif len(signals) == 1:
            warnings.append(
                f"{rel}: god-file signal: {signals[0]} ({count} lines)")

    dup_top, dup_total = find_duplicates(
        file_lines, cfg["duplicate_window"], cfg["duplicate_report_top"])
    duplicates = [
        {"locations": [f"{rel}:{line}" for rel, line in block]}
        for block in dup_top
    ]
    if dup_total > cfg["duplicate_fail_blocks"]:
        failures.append(
            f"{dup_total} duplicated blocks "
            f"(> {cfg['duplicate_fail_blocks']} allowed) — extract a "
            "shared helper/component")
    elif dup_total:
        warnings.append(f"{dup_total} duplicated block(s) found")

    if cfg["todo_limit"] is not None and todo_total > cfg["todo_limit"]:
        failures.append(
            f"{todo_total} TODO/FIXME markers (limit {cfg['todo_limit']})")

    return {
        "root": str(root),
        "files_checked": checked,
        "failures": failures,
        "warnings": warnings,
        "duplicates": duplicates,
        "duplicate_blocks_total": dup_total,
        "todo_fixme_total": todo_total,
        "ok": not failures,
    }


def print_report(result: dict) -> None:
    print(f"Code guard: {result['root']} "
          f"({result['files_checked']} files checked)")
    if result["failures"]:
        print(f"\nFAILURES ({len(result['failures'])}):")
        for item in result["failures"]:
            print(f"  ✗ {item}")
    if result["warnings"]:
        print(f"\nWarnings ({len(result['warnings'])}):")
        for item in result["warnings"]:
            print(f"  ! {item}")
    if result["duplicates"]:
        print(f"\nTop duplicated blocks "
              f"({result['duplicate_blocks_total']} total):")
        for dup in result["duplicates"]:
            print("  = " + ", ".join(dup["locations"]))
    print(f"\nTODO/FIXME markers: {result['todo_fixme_total']}")
    print("Result: " + ("OK" if result["ok"] else "FAILED"))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Code-structure guard (file size, god-files, "
                    "duplicates). Never modifies files.")
    parser.add_argument("root", nargs="?", default=".",
                        help="repository root (default: current directory)")
    parser.add_argument("--json", action="store_true",
                        help="machine-readable JSON report")
    parser.add_argument("--config", type=Path, default=None,
                        help="path to guard.json (default: <root>/guard.json)")
    args = parser.parse_args(argv)
    root = Path(args.root)
    if not root.is_dir():
        print(f"error: {root} is not a directory", file=sys.stderr)
        return 2
    try:
        cfg = load_config(root, args.config)
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    result = run(root.resolve(), cfg)
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print_report(result)
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
