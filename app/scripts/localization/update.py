#!/usr/bin/env python3
"""Keeps the English table in step with the code. Run from anywhere: python3 scripts/localization/update.py

1. wrap.py wraps every new interface text in L("…") (texts already wrapped are left alone).
2. fixups.py applies the hand fixes the wrapper can't decide (identifiers, CSV columns, word order).
3. Every L("…") template in Sources is collected and checked against en/*.txt.
4. Sources/ShizumiLocalization/English+Table.swift is rebuilt from en/*.txt.

A text without a line in en/*.txt shows in Portuguese in the English interface. Add it as
"Portuguese text => English text", keeping {1}, {2}… (a translation may reorder or drop them).
--check only reports, changing nothing: it fails when a text has no translation.
"""
import json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
os.chdir(ROOT)
check = '--check' in sys.argv

# Files that hold machine text only (parsers, wire formats, network headers) or the client portal's own
# Portuguese pages, which follow the portal's language rather than this Mac's.
EXCLUDED = {
    'Greeting.swift', 'Radar.swift', 'ReceiptText.swift', 'StatementImport.swift', 'ICSExporter.swift',
    'Projection.swift', 'ClientReporter.swift', 'PortalWire.swift', 'SecretFilter.swift', 'PortalHTTP.swift',
    'GitHubClient.swift', 'HTTPStreaming.swift', 'FeedGuard.swift',
}
files = []
for module in ['ShizumiApp', 'ShizumiDesign', 'ShizumiCore', 'ShizumiStore']:
    for folder, _, names in os.walk(os.path.join('Sources', module)):
        for name in sorted(names):
            if name.endswith('.swift') and name not in EXCLUDED and not name.startswith('Migrations'):
                files.append(os.path.join(folder, name))

if not check:
    subprocess.check_call([sys.executable, os.path.join(HERE, 'wrap.py'), '/dev/null'] + files)
    subprocess.check_call([sys.executable, os.path.join(HERE, 'fixups.py')])

namespace = {'__file__': os.path.join(HERE, 'wrap.py')}
exec(open(os.path.join(HERE, 'wrap.py')).read().split('def main():')[0], namespace)
scan_literal = namespace['scan_literal']
used = set()
for path in subprocess.check_output(['grep', '-rlE', r'(^|[^\w.])L\(', 'Sources', '--include=*.swift']).decode().split():
    source = open(path, encoding='utf8').read()
    for match in re.finditer(r'(?<![\w.])L\(\s*"', source):
        _, parts, _ = scan_literal(source, match.end() - 1)
        used.add(''.join(part[1] for part in parts if part[0] == 't'))

translated = set()
for name in os.listdir(os.path.join(HERE, 'en')):
    for line in open(os.path.join(HERE, 'en', name), encoding='utf8'):
        if ' => ' in line:
            translated.add(line.split(' => ', 1)[0])
# Names, product names and texts that read the same in English.
SAME = set(open(os.path.join(HERE, 'same.txt'), encoding='utf8').read().split('\n'))
missing = sorted(used - translated - SAME)
for text in missing:
    print('untranslated:', text)
report = os.path.join(ROOT, 'build', 'localization-used.json')
os.makedirs(os.path.dirname(report), exist_ok=True)
json.dump([[text, ''] for text in sorted(used)], open(report, 'w'), ensure_ascii=False)
if not check:
    subprocess.check_call([sys.executable, os.path.join(HERE, 'build_table.py'), report])
print(len(used), 'texts,', len(missing), 'without English')
sys.exit(1 if check and missing else 0)
