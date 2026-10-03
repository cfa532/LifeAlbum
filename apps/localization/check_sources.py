"""Static literal-key coverage for shipped client code (not a runtime test).

Dynamic keys and raw UI text still require source review. Decode Vue attribute
entities and source escapes so accessibility labels and multiline keys count.
"""
import ast
import html
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LITERAL = r'''("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')'''
CALL = re.compile(r'\b(?:L|t)\(\s*' + LITERAL)
STATUS = re.compile(r'\bputBackupStatus\([^,\n]+,\s*' + LITERAL)


def literal_keys(source):
    source = html.unescape(source)
    for pattern in (CALL, STATUS):
        for match in pattern.finditer(source):
            yield ast.literal_eval(match.group(1)), source.count('\n', 0, match.start()) + 1


def validate_sources(keys):
    counts = {}
    missing = []
    for client, root, suffixes in (
        ('Android', ROOT / 'apps/lifedrive-android/app/src', {'.kt'}),
        ('iOS', ROOT / 'apps/lifedrive-ios', {'.swift'}),
        ('web', ROOT / 'apps/inoku-web-demo/src', {'.ts', '.vue'}),
    ):
        used = set()
        for path in sorted(root.rglob('*')):
            if path.suffix not in suffixes or 'Tests' in path.parts:
                continue
            for key, line in literal_keys(path.read_text()):
                used.add(key)
                if key not in keys:
                    missing.append(f'{path.relative_to(ROOT)}:{line}: {key}')
        counts[client] = len(used)
    if missing:
        raise ValueError('Missing catalog keys:\n' + '\n'.join(missing))
    print('Literal-key coverage: ' + ', '.join(f'{name} {count}' for name, count in counts.items()))
