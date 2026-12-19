#!/usr/bin/env python3
"""Check Simplified Chinese coverage for the Poki iOS app.

The check has two halves:

1. Every String Catalog under native/ios-app must give each translatable key a
   non-empty zh-Hans value (and a zh-Hant value when the catalog carries any
   zh-Hant localization). Keys marked "shouldTranslate": false are intentional
   source terms, such as the Dream pass, and are reported separately.
2. SwiftUI / Foundation localization call sites in the app, widget and shared
   sources must point at a key that exists in the matching String Catalog.
   String interpolation is normalized the same way Xcode writes catalog keys:
   "%@", "%lld", "%1$@" and similar format specifiers become one placeholder.

Exit status is 0 only when neither check finds a gap. Use --report PATH to
refresh docs/merge/LOCALIZATION-zh.md.
"""
from __future__ import annotations

import argparse
import datetime as _dt
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP_REL = Path("native/ios-app")
TARGET_LOCALE = "zh-Hans"
SECOND_LOCALE = "zh-Hant"
ANY_TABLE = "*"
DEFAULT_TABLE = "Localizable"
PLACEHOLDER = "\ufdd0"

# Xcode writes Swift interpolation into catalog keys as printf-style formats.
FORMAT_RE = re.compile(
    r"%(?:\d+\$)?(?:lld|ld|d|@|f|\.\d+f|s|u|lu|llu|zd|zu)|%#@[A-Za-z0-9_]+@"
)
CJK_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]")

# Views and controls whose first string-literal argument is a localized key.
UI_CALLS = (
    "Text|Button|Label|Toggle|Picker|Section|TextField|SecureField|Stepper|Link|"
    "NavigationLink|Tab|LabeledContent|ContentUnavailableView|Gauge|ProgressView|"
    "Menu|DisclosureGroup|GroupBox|WindowGroup|Commands|CommandGroup|MultiDatePicker|"
    "DatePicker|ColorPicker"
)
PREFIX_PATTERNS = [
    re.compile(r"\b(?:" + UI_CALLS + r")\s*\(\s*$"),
    re.compile(r"\bString\s*\(\s*localized\s*:\s*$"),
    re.compile(r"\bLocalizedStringResource\s*\(\s*$"),
    re.compile(r"\bLocalizedStringKey\s*\(\s*$"),
    re.compile(r"\bNSLocalizedString\s*\(\s*$"),
    re.compile(r"\.localized\s*\(\s*$"),
    re.compile(r"\bAppLocalization\.text\s*\(\s*$"),
    re.compile(
        r"\.(?:navigationTitle|navigationBarTitle|alert|confirmationDialog|"
        r"accessibilityLabel|accessibilityHint|accessibilityValue|help|badge)\s*\(\s*$"
    ),
    # Custom views whose stored parameters are LocalizedStringKey. The second form
    # covers a labeled argument that follows an earlier argument in the same call.
    re.compile(r"\bSettingsRow\s*\(\s*(?:title|caption)\s*:\s*$"),
]
CUSTOM_KEY_VIEWS = (
    "SettingsRow|SettingsHeader|SettingsLabel|SettingsPill|MemoryHeader|MemoryPill|"
    "MemoryChip|MemoryEmptyCard|ConnectorChoice|MacStatusPill|MacInputFieldSection|"
    "GroupedSection|StartButtons|StartHero|HoldToAllowButton|HoldButton|GuideLine|"
    "MainAction|SignerAction|VoiceWarning"
)
PREFIX_PATTERNS += [
    re.compile(r"\b(?:" + CUSTOM_KEY_VIEWS + r")\s*\(\s*$"),
    re.compile(
        r"\b(?:" + CUSTOM_KEY_VIEWS + r")\s*\([^()]*\b(?:"
        r"title|caption|label|header|footer|message|about|primary|secondary|line|"
        r"hint|text|prompt|detail|subtitle)\s*:\s*$"
    ),
]
LOCALIZED_RESOURCE_PREFIX = re.compile(
    r"\b(?:String\s*\(\s*localized\s*:|LocalizedStringResource\s*\(|"
    r"LocalizedStringKey\s*\(|NSLocalizedString\s*\(|\.localized\s*\()\s*$"
)
TABLE_ARG_RE = re.compile(r"^\s*,\s*(?:table|tableName)\s*:\s*(.+?)(?=,|\)|$)", re.S)
TABLE_LITERAL_RE = re.compile(r'^\s*"([^"]+)"\s*$')


@dataclass
class CatalogInfo:
    path: Path
    table: str
    keys: set[str] = field(default_factory=set)
    normalized: set[str] = field(default_factory=set)
    total: int = 0
    skipped: list[str] = field(default_factory=list)
    missing: list[tuple[str, str]] = field(default_factory=list)
    second_missing: list[tuple[str, str]] = field(default_factory=list)
    # Does this catalog carry any localization in the secondary locale?
    has_second_locale: bool = False


@dataclass
class SourceRef:
    path: Path
    line: int
    key: str
    table: str
    excerpt: str


def normalize_catalog_key(key: str) -> str:
    # A literal percent sign is stored as "%%" in a format key.
    key = key.replace("%%", "%")
    return FORMAT_RE.sub(PLACEHOLDER, key)


def localization_leaves(localization: dict) -> list[str | None]:
    """Return every string value under one language, including plural variants."""
    leaves: list[str | None] = []
    unit = localization.get("stringUnit")
    if isinstance(unit, dict):
        leaves.append(unit.get("value"))
    variations = localization.get("variations")
    if isinstance(variations, dict):
        for group in variations.values():
            if not isinstance(group, dict):
                continue
            for variant in group.values():
                if isinstance(variant, dict):
                    leaves.extend(localization_leaves(variant))
    return leaves


def localization_missing(localization: dict | None) -> str | None:
    if not isinstance(localization, dict):
        return "missing"
    leaves = localization_leaves(localization)
    if not leaves:
        return "empty"
    if any(value is None or not value.strip() for value in leaves):
        return "empty"
    return None


def load_catalogs(app_dir: Path) -> dict[str, CatalogInfo]:
    catalogs: dict[str, CatalogInfo] = {}
    for path in sorted(app_dir.rglob("*.xcstrings")):
        data = json.loads(path.read_text(encoding="utf-8"))
        info = CatalogInfo(path=path, table=path.stem)
        strings = data.get("strings", {})
        info.total = len(strings)
        info.has_second_locale = any(
            SECOND_LOCALE in (value.get("localizations") or {}) for value in strings.values()
        )
        for key, entry in strings.items():
            if not isinstance(entry, dict):
                info.missing.append((key, "invalid entry"))
                continue
            localizations = entry.get("localizations") or {}
            if entry.get("shouldTranslate") is False:
                info.skipped.append(key)
                continue
            info.keys.add(key)
            info.normalized.add(normalize_catalog_key(key))
            reason = localization_missing(localizations.get(TARGET_LOCALE))
            if reason:
                info.missing.append((key, reason))
            if info.has_second_locale and SECOND_LOCALE != TARGET_LOCALE:
                reason = localization_missing(localizations.get(SECOND_LOCALE))
                if reason:
                    info.second_missing.append((key, reason))
        catalogs[info.table] = info
    return catalogs


# --- Swift literal scanner -------------------------------------------------

def read_string_literal(text: str, start: int) -> tuple[str, int]:
    """Read a Swift string literal beginning at start; return (content, end)."""
    n = len(text)
    triple = text.startswith('"""', start)
    i = start + (3 if triple else 1)
    out: list[str] = []
    while i < n:
        if triple and text.startswith('"""', i):
            return "".join(out), i + 3
        ch = text[i]
        if not triple and ch == '"':
            return "".join(out), i + 1
        if not triple and ch == "\n":
            # Unterminated single-line literal; stop so one bad line cannot eat a file.
            return "".join(out), i
        if ch == "\\":
            nxt = text[i + 1] if i + 1 < n else ""
            if nxt == "(":
                # Swift interpolation: consume through its matching parenthesis.
                j = i + 2
                depth = 1
                while j < n and depth:
                    if text[j] == '"':
                        _, j = read_string_literal(text, j)
                        continue
                    if text[j] == "(":
                        depth += 1
                    elif text[j] == ")":
                        depth -= 1
                    j += 1
                out.append(PLACEHOLDER)
                i = j
                continue
            escape = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", '"': '"', "'": "'", "\\": "\\"}.get(nxt)
            if escape is not None:
                out.append(escape)
                i += 2
                continue
            if nxt == "u" and i + 2 < n and text[i + 2] == "{":
                end = text.find("}", i + 3)
                if end != -1:
                    try:
                        out.append(chr(int(text[i + 3:end], 16)))
                    except ValueError:
                        pass
                    i = end + 1
                    continue
            out.append(nxt)
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out), i


def iter_string_literals(text: str):
    """Yield (start, end, content) for every ordinary Swift string literal."""
    i = 0
    n = len(text)
    while i < n:
        if text.startswith("//", i):
            newline = text.find("\n", i)
            i = n if newline < 0 else newline + 1
            continue
        if text.startswith("/*", i):
            depth = 1
            j = i + 2
            while j < n and depth:
                if text.startswith("/*", j):
                    depth += 1
                    j += 2
                elif text.startswith("*/", j):
                    depth -= 1
                    j += 2
                else:
                    j += 1
            i = j
            continue
        ch = text[i]
        if ch == '"':
            start = i
            content, end = read_string_literal(text, i)
            # Skip raw string literals (#"..."#), which are not localized keys here.
            if start > 0 and text[start - 1] == "#":
                i = end
                continue
            yield start, end, content
            i = end
            continue
        i += 1


def line_number(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def table_for_literal(text: str, end: int, prefix: str) -> str:
    """Resolve which catalog a localized literal refers to."""
    # SwiftUI Text/Label/Button initializers take an optional tableName:
    # argument, and Foundation's localized constructors take table: / tableName:.
    # Both follow the literal directly. A non-literal expression is resolved
    # against every catalog because the key is still statically known.
    suffix = text[end:end + 240]
    match = re.match(r"\s*,\s*(?:table|tableName)\s*:\s*([^,)]+)", suffix)
    if not match:
        return DEFAULT_TABLE
    expression = match.group(1).strip()
    literal = TABLE_LITERAL_RE.match(expression)
    if literal:
        return literal.group(1)
    return ANY_TABLE


def source_key_matches(content: str, catalogs: dict[str, CatalogInfo], table: str) -> bool:
    if CJK_RE.search(content):
        # Already Chinese at the call site (for example the Updates screens); this
        # check looks for missing Chinese, so these need no catalog key.
        return True
    wanted = content if PLACEHOLDER in content else normalize_catalog_key(content)
    if table == ANY_TABLE:
        return any(wanted in info.normalized for info in catalogs.values())
    info = catalogs.get(table)
    if info is None:
        return False
    return content in info.keys or wanted in info.normalized


def scan_sources(app_dir: Path, catalogs: dict[str, CatalogInfo]) -> tuple[list[SourceRef], int, int]:
    missing: list[SourceRef] = []
    literals_seen = 0
    visible_keys = 0
    scan_dirs = [name for name in ("Poki", "PokiWidgets", "PokiTunnel", "Shared") if (app_dir / name).is_dir()]
    for directory in scan_dirs:
        for path in sorted((app_dir / directory).rglob("*.swift")):
            # Tests and generated files never ship as app UI.
            if "Tests" in path.parts or path.name.endswith("Tests.swift"):
                continue
            text = path.read_text(encoding="utf-8")
            for start, end, content in iter_string_literals(text):
                literals_seen += 1
                prefix = text[max(0, start - 160):start]
                if not any(pattern.search(prefix) for pattern in PREFIX_PATTERNS):
                    continue
                if not content.strip() and PLACEHOLDER not in content:
                    continue
                visible_keys += 1
                table = table_for_literal(text, end, prefix)
                if source_key_matches(content, catalogs, table):
                    continue
                ln = line_number(text, start)
                line_start = text.rfind("\n", 0, start) + 1
                line_end = text.find("\n", end)
                if line_end < 0:
                    line_end = len(text)
                excerpt = text[line_start:line_end].strip()
                if len(excerpt) > 180:
                    excerpt = excerpt[:177] + "..."
                missing.append(SourceRef(path=path.relative_to(app_dir), line=ln, key=content,
                                         table=table, excerpt=excerpt))
    return missing, visible_keys, literals_seen


def render_report(app_dir: Path, catalogs: dict[str, CatalogInfo], missing: list[SourceRef],
                  visible_keys: int, literals_seen: int, generated: str) -> str:
    catalog_rows = []
    total_keys = total_same = total_second_missing = total_skipped = 0
    for info in catalogs.values():
        rel = info.path.relative_to(app_dir.parent.parent).as_posix()
        translated = len(info.keys) - len(info.missing)
        second = ("—" if not info.has_second_locale
                  else f"{len(info.keys) - len(info.second_missing)}/{len(info.keys)}")
        catalog_rows.append(
            f"| {rel} | {info.total} | {translated}/{len(info.keys)} | {second} | "
            f"{len(info.skipped)} | {len(info.missing)} |"
        )
        total_keys += info.total
        total_same += len(info.missing)
        total_second_missing += len(info.second_missing)
        total_skipped += len(info.skipped)

    lines = [
        "# iOS 简体中文本地化检查报告",
        "",
        f"生成时间：{generated}（由 `python tools/l10n/check_zh.py --report docs/merge/LOCALIZATION-zh.md` 生成）",
        "",
        "## 结论",
        "",
        f"- String Catalog 审计：共 {len(catalogs)} 个目录、{total_keys} 个 key；"
        f"缺 {TARGET_LOCALE} 或为空的 key **{total_same}** 个，"
        f"缺 {SECOND_LOCALE} 或为空的 key **{total_second_missing}** 个。",
        f"- 源码可见字符串扫描：扫描 {literals_seen} 个 Swift 字符串字面量，其中 "
        f"{visible_keys} 个是本地化调用点；未在对应 String Catalog 找到的 key **"
        f"{len(set((str(m.path), m.key, m.table) for m in missing))}** 个。",
        f"- 有意不翻译（`shouldTranslate: false`）：{total_skipped} 个（如 Dream）。",
        "",
        "退出码：0 表示无缺口；1 表示存在上述任一缺口。报告中的“—”表示该目录不含繁体中文。",
        "",
        "## String Catalog 审计",
        "",
        "| 文件 | 全部 key | 简体中文覆盖 | 繁体中文覆盖 | 不翻译 | 缺口 |",
        "| --- | ---: | ---: | ---: | ---: | ---: |",
        *catalog_rows,
        "",
    ]
    skipped_notes = []
    for info in catalogs.values():
        for key in info.skipped:
            skipped_notes.append(f"`{info.table}` / `{key}`")
    if skipped_notes:
        lines += ["有意不翻译的 key（`shouldTranslate: false`，不参与缺口判定）：", "",
                  *[f"- {note}" for note in skipped_notes], ""]
    gaps = [(info, key, reason) for info in catalogs.values() for key, reason in info.missing]
    if gaps:
        lines += ["### 目录缺口", "", "| 目录 | key | 原因 |", "| --- | --- | --- |"]
        lines += [f"| `{info.table}` | `{key}` | {reason} |" for info, key, reason in gaps]
        lines.append("")
    else:
        lines += ["目录审计未发现缺失或空白的简体中文条目。", ""]
    second_gaps = [(info, key, reason) for info in catalogs.values()
                   for key, reason in info.second_missing]
    if second_gaps:
        lines += ["### 繁体中文缺口（目录本身含繁体中文时）", "",
                  "| 目录 | key | 原因 |", "| --- | --- | --- |"]
        lines += [f"| `{info.table}` | `{key}` | {reason} |" for info, key, reason in second_gaps]
        lines.append("")
    lines += [
        "## 源码可见字符串扫描",
        "",
        "检查的调用点：SwiftUI `Text` / `Button` / `Label` / `Toggle` / `Picker` / `Section` / "
        "`TextField` / `SecureField` / `Stepper` / `Link` / `NavigationLink` / `Tab` / "
        "`LabeledContent` / `ContentUnavailableView` 等，`.navigationTitle` / `.alert` / "
        "`.confirmationDialog` / `.accessibilityLabel` / `.help` 等修饰符，"
        "`LocalizedStringResource` / `LocalizedStringKey` / `String(localized:)` / "
        "`NSLocalizedString`，`AppLocalization.text`，以及 `SettingsRow(title:)` 的 "
        "`LocalizedStringKey` 字面量。插值按 Xcode 规则归一化为 `%@` / `%lld` 等格式占位符。",
        "",
        "扫描目录：`native/ios-app/{Poki,PokiWidgets,PokiTunnel,Shared}`（排除测试与生成文件）。",
        "",
    ]
    if missing:
        lines += ["### 源码缺口", "",
                  "| 文件:行 | 目录 | key | 代码 |", "| --- | --- | --- | --- |"]
        for ref in missing:
            excerpt = ref.excerpt.replace("|", "\\|")
            lines.append(f"| `{ref.path.as_posix()}:{ref.line}` | `{ref.table}` | `{ref.key}` | `{excerpt}` |")
        lines.append("")
    else:
        lines += ["源码扫描未发现缺少对应目录条目的可见本地化字符串。", ""]
    lines += [
        "## 已知非缺口与边界",
        "",
        "- `Dream` 是产品内固定名称，`Localizable.xcstrings` 中标记 `shouldTranslate: false`，"
        "术语表规定不在任何语言中翻译，因此目录中不提供中文条目是预期状态。",
        "- 仅更换大小写/占位符（如 `Poki`、`API`、`Apple ID`、`OpenAI`、`PIN` 等品牌或缩写）的"
        "中文值与英文相同，属于有意保留。",
        "- 源码中以 `Text(verbatim:)` 写死的中文文案（例如此分支 `Poki/Updates` 的既有页面）"
        "已是简体中文，但未进入 String Catalog，切换英文/繁体时不会随界面语言变化；"
        "它们不在本检查的“缺中文”口径内。",
        "- 运行时动态拼接的 key（如 `LocalizedStringResource(key, table: ...)`）无法静态枚举；"
        "对应文案仍由目录审计覆盖。",
        "- 源码扫描只覆盖 `Text` 等本地化调用点的字面量；传入 `String` 参数且未用 "
        "`AppLocalization.text` 包裹的文案不会被 SwiftUI 自动本地化，需要构建时另行审查。",
        "",
        "## 复跑",
        "",
        "```sh",
        "python tools/l10n/check_zh.py",
        "python tools/l10n/check_zh.py --report docs/merge/LOCALIZATION-zh.md",
        "```",
        "",
    ]
    return "\n".join(lines)


def main(argv: list[str]) -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    except AttributeError:
        pass
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=ROOT,
                        help="repository root (default: directory two levels above this script)")
    parser.add_argument("--report", type=Path, default=None,
                        help="write the Markdown report to this path")
    parser.add_argument("--quiet", action="store_true", help="only print the summary and gaps")
    args = parser.parse_args(argv)

    root = args.root.resolve()
    app_dir = root / APP_REL
    if not app_dir.is_dir():
        print(f"error: iOS app directory not found: {app_dir}", file=sys.stderr)
        return 2

    catalogs = load_catalogs(app_dir)
    missing, visible_keys, literals_seen = scan_sources(app_dir, catalogs)
    generated = _dt.datetime.now().strftime("%Y-%m-%d %H:%M")

    catalog_gap_count = sum(len(info.missing) + len(info.second_missing) for info in catalogs.values())
    source_gap_count = len({(str(ref.path), ref.line, ref.key, ref.table) for ref in missing})

    print(f"String Catalogs: {len(catalogs)} files, {sum(i.total for i in catalogs.values())} keys, "
          f"{catalog_gap_count} gap(s)")
    for info in catalogs.values():
        if info.missing or info.second_missing:
            print(f"  {info.path.name}: {len(info.missing)} {TARGET_LOCALE} gap(s), "
                  f"{len(info.second_missing)} {SECOND_LOCALE} gap(s)")
            for key, reason in info.missing:
                print(f"    [{TARGET_LOCALE} {reason}] {key!r}")
            for key, reason in info.second_missing:
                print(f"    [{SECOND_LOCALE} {reason}] {key!r}")
    print(f"Swift source: {literals_seen} literals scanned, {visible_keys} localized call sites, "
          f"{source_gap_count} unresolved key(s)")
    if not args.quiet:
        for ref in missing:
            print(f"  {ref.path.as_posix()}:{ref.line} [{ref.table}] {ref.key!r}")
    for info in catalogs.values():
        if info.skipped:
            print(f"  intentional untranslated in {info.table}: {', '.join(info.skipped)}")

    if args.report:
        report = render_report(app_dir, catalogs, missing, visible_keys, literals_seen, generated)
        target = args.report if args.report.is_absolute() else root / args.report
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(report, encoding="utf-8")
        print(f"report written: {target}")

    return 1 if (catalog_gap_count or source_gap_count) else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
