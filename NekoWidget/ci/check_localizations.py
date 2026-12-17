"""Fast bilingual checks. This is a guard for common Swift literals, not a Swift parser."""
import json
from pathlib import Path
import re
import sys
from collections import Counter

ROOT = Path(__file__).resolve().parents[1]
CATALOGS = ROOT / "Shared/Localization"
JAPANESE = re.compile(r"[ぁ-ヿ㐀-鿿]")
TOKEN = re.compile(r"%(?:(\d+)\$)?([-+#0]*\d*(?:\.\d+)?)(hh|ll|[hlqztj])?([@diuoxXfFeEgGcCsSpaA])")
LITERAL = re.compile(
    r'\b(NSLocalizedString|NekoOutput\.(?:label|invitation)|Text|Button|Label|Menu|Toggle|Picker|Section|'
    r'TextField|Link|GroupBox|DisclosureGroup|DatePicker|LabeledContent|ContentUnavailableView|'
    r'ProgressView|accessibilityLabel|accessibilityHint|accessibilityValue|navigationTitle|'
    r'confirmationDialog|alert|String\(localized:)\s*(?:\(\s*|(?<=:)\s*)(verbatim:\s*)?"((?:[^"\\]|\\.)*)"'
)
# Names of language options intentionally stay in the language they describe.
ENDONYMS = {"日本語", "日本語 · 編集"}


def signature(value):
    fields = Counter()
    sequential = 0
    modes = set()
    for match in TOKEN.finditer(value.replace("%%", "")):
        index, _, size, kind = match.groups()
        modes.add(index is None)
        sequential += 1
        fields[(int(index) if index else sequential, size, kind)] += 1
    if len(modes) > 1:
        raise ValueError("mixed positional and sequential placeholders")
    return fields, Counter(re.findall(r"\$\{[^}]+\}", value)), value.count("%%")


def validate(key, entry):
    if not key.strip():
        raise ValueError("empty source")
    for language in ("ja", "en"):
        data = entry["localizations"][language]
        if "stringUnit" in data:
            unit = data["stringUnit"]
            values = [unit["value"]]
        else:
            unit = data["stringSet"]
            values = unit["values"]
        if unit["state"] != "translated" or not values:
            raise ValueError(language + " translation incomplete")
        for value in values:
            if not value.strip():
                raise ValueError(language + " translation blank")
            if language == "ja" and value != key:
                raise ValueError("Japanese text differs from source")
            if language == "en" and JAPANESE.search(key) and value == key:
                raise ValueError("Japanese copied to English")
            if signature(key) != signature(value):
                raise ValueError(language + " placeholders differ")


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate key: " + key[:80])
        result[key] = value
    return result


def release_text(source):
    # Discard debug-only fixtures, retaining the production #else and line numbers.
    stack = []
    for line in source.splitlines():
        text = line.strip()
        if text.startswith("#if "):
            stack.append(text[4:].strip() in {"DEBUG", "INTERNAL_PRESENTATION", "DEBUG || INTERNAL_PRESENTATION"})
        elif text.startswith(("#else", "#elseif")) and stack:
            stack[-1] = False
        elif text.startswith("#endif") and stack:
            stack.pop()
        yield "" if any(stack) or text.startswith("//") else line


def missing(source, keys):
    text = "\n".join(release_text(source))
    for match in LITERAL.finditer(text):
        call, verbatim, literal = match.groups()
        if not JAPANESE.search(literal):
            continue
        if verbatim and literal in ENDONYMS:
            continue
        key = literal.replace(r"\n", "\n").replace(r'\"', '"')
        if verbatim or key not in keys:
            yield text.count("\n", 0, match.start()) + 1, call, literal


def main():
    errors = []
    catalogs = {}
    for name in ("Localizable", "AppShortcuts"):
        catalog = json.loads((CATALOGS / (name + ".xcstrings")).read_text(encoding="utf8"),
                             object_pairs_hook=unique)
        if catalog["sourceLanguage"] != "ja" or not catalog["strings"]:
            raise ValueError(f"{name}: expected Japanese source and nonempty catalog")
        catalogs[name] = catalog["strings"]
        for key, value in catalogs[name].items():
            try:
                validate(key, value)
            except (ValueError, KeyError, TypeError) as error:
                errors.append(f"{name}: {key[:80]!r}: {error}")
    count = 0
    for directory in ("NekoWidget", "NekoWidgetWidget", "NekoWidgetShareExtension", "Shared"):
        paths = sorted((ROOT / directory).rglob("*.swift"))
        if not paths:
            raise ValueError(f"No Swift files in {directory}")
        for path in paths:
            count += 1
            for line, call, key in missing(path.read_text(encoding="utf8"), catalogs["Localizable"]):
                errors.append(f"{path.relative_to(ROOT)}:{line}: {call} requires localization: {key[:80]}")
    print(f"Checked {sum(map(len, catalogs.values()))} catalog entries and {count} Swift files")
    for message in errors:
        print(message, file=sys.stderr)
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
