"""Guard checks: god-file signals, duplicates, allowlist, headers.

Imported by guard.py from the same directory. See docs/ARCHITECTURE.md.
"""

import datetime
import hashlib
import re

FUNC_RE = re.compile(
    r"^(?:export\s+)?(?:async\s+)?function\s+\w+"
    r"|^(?:export\s+)?(?:const|let|var)\s+\w+\s*=\s*(?:async\s*)?\("
    r"|^def\s+\w+|^class\s+\w+"
    r"|^\s{0,4}(?:public|private|protected|static|final|abstract|\s)*"
    r"function\s+\w+"
    r"|^(?:export\s+)?(?:abstract\s+)?class\s+\w+"
    r"|^(?:fun|func)\s+\w+",
    re.MULTILINE,
)
ROUTE_RE = re.compile(
    r"\b(?:app|router|server|fastify|Route|route)\s*(?:\.|::)\s*"
    r"(?:get|post|put|patch|delete|all|use|any|match)\s*\("
)
SQL_RE = re.compile(
    r"\b(?:SELECT\s+.+\s+FROM|INSERT\s+INTO|UPDATE\s+\w+\s+SET|"
    r"DELETE\s+FROM|CREATE\s+TABLE|ALTER\s+TABLE)\b",
    re.IGNORECASE,
)
TODO_RE = re.compile(r"\b(?:TODO|FIXME|XXX|HACK)\b")



def god_signals(text: str, cfg: dict) -> list[str]:
    """Heuristic god-file signals; each returned string is one signal."""
    signals = []
    functions = len(FUNC_RE.findall(text))
    if functions > cfg["god_function_limit"]:
        signals.append(f"{functions} top-level functions/classes")
    routes = len(ROUTE_RE.findall(text))
    if routes > cfg["god_route_limit"]:
        signals.append(f"{routes} route registrations")
    sql = len(SQL_RE.findall(text))
    if sql > cfg["god_sql_limit"]:
        signals.append(f"{sql} SQL statements")
    return signals


def normalize_line(line: str) -> str:
    """Normalize a line for duplicate detection; '' = insignificant."""
    stripped = line.strip()
    if len(stripped) < 4:
        return ""
    if stripped.startswith(("//", "#", "*", "/*", "<!--")):
        return ""
    if stripped in {"{", "}", "};", ")", ");", "end", "fi", "done"}:
        return ""
    return re.sub(r"\s+", " ", stripped)


def find_duplicates(files: dict[str, list[str]], window: int, top: int):
    """Hash normalized line windows; return blocks seen in 2+ locations."""
    seen: dict[str, list[tuple[str, int]]] = {}
    for rel, lines in files.items():
        normalized = [(i + 1, normalize_line(l)) for i, l in enumerate(lines)]
        significant = [(n, t) for n, t in normalized if t]
        for i in range(len(significant) - window + 1):
            chunk = significant[i:i + window]
            digest = hashlib.sha1(
                "\n".join(t for _, t in chunk).encode()
            ).hexdigest()
            seen.setdefault(digest, []).append((rel, chunk[0][0]))
    blocks = []
    for locations in seen.values():
        # Collapse overlapping windows of the same duplicated region:
        # keep a location only if it is not within `window` lines of a
        # previously kept location in the same file.
        kept: list[tuple[str, int]] = []
        for rel, line in sorted(locations):
            if any(r == rel and abs(line - l) < window for r, l in kept):
                continue
            kept.append((rel, line))
        if len(kept) >= 2:
            blocks.append(kept)
    blocks.sort(key=len, reverse=True)
    return blocks[:top], len(blocks)


def check_allowlist(cfg: dict, today: datetime.date):
    """Return (allowed_paths, failures) validating reason + expiry."""
    allowed, failures = set(), []
    permanent = {"bootstrap.sh", "install.sh", "update.sh",
                 "uninstall.sh", "migrate.sh", "deploy.sh"}
    for entry in cfg["allowlist"]:
        path = entry.get("path", "")
        reason = (entry.get("reason") or "").strip()
        expires_raw = entry.get("expires", "")
        # Installer entry points are permanently allowlisted with
        # exactly this reason and no expiry; legacy entries expire.
        if path in permanent and reason == "single-file installer entry point" \
                and not expires_raw:
            allowed.add(path)
            continue
        if not path or not reason or not expires_raw:
            failures.append(
                f"allowlist entry {entry!r}: path, reason and expires "
                "are all required")
            continue
        try:
            expires = datetime.date.fromisoformat(expires_raw)
        except ValueError:
            failures.append(
                f"allowlist {path}: expires {expires_raw!r} is not a "
                "YYYY-MM-DD date")
            continue
        if expires < today:
            failures.append(
                f"allowlist {path} EXPIRED on {expires} ({reason}) — "
                "fix the file or renew consciously with a new date")
            continue
        allowed.add(path)
    return allowed, failures




def header_block_lines(lines: list[str]) -> int:
    """Leading comment/docstring block size; shebang/set lines skipped.

    Comment policy: headers stay at most 5 lines, guard warns above 10,
    because docs/ is authoritative and headers only state purpose,
    the key invariant and the docs reference.
    """
    i = 0
    while i < len(lines) and (
            not lines[i].strip() or lines[i].startswith("#!")
            or re.match(r"set\s+-[A-Za-z]+", lines[i])):
        i += 1
    if i < len(lines) and lines[i].lstrip().startswith('"""'):
        j = i
        while j < len(lines):
            if '"""' in lines[j][3:] or (j > i and '"""' in lines[j]):
                return j - i + 1
            j += 1
        return len(lines) - i
    count = 0
    while i < len(lines) and re.match(r"\s*(#|//)", lines[i]):
        count += 1
        i += 1
    return count
