#!/usr/bin/env python3
"""Wraps user-facing Swift string literals in L(...). Idempotent: literals already inside L( are left alone.
Usage: wrap.py [--dry] report.json file.swift...
"""
import re, sys, json, os

SKIP_LINES = set()   # "path:line" pairs never wrapped
SKIP_STRINGS = set()
cfg = os.path.join(os.path.dirname(__file__), 'skip.json')
if os.path.exists(cfg):
    j = json.load(open(cfg)); SKIP_LINES = set(j.get('lines', [])); SKIP_STRINGS = set(j.get('strings', []))

def scan_literal(src, i):
    """src[i] == '"'. Returns (end, parts, multiline)."""
    ml = src.startswith('"""', i); q = '"""' if ml else '"'
    j = i + len(q); parts = []; b = j
    while True:
        if src.startswith('\\(', j):
            parts.append(('t', src[b:j])); k = j + 2; d = 1; cs = k
            while d:
                ch = src[k]
                if ch == '"':
                    k = scan_literal(src, k)[0]; continue
                if ch == '(': d += 1
                elif ch == ')': d -= 1
                k += 1
            parts.append(('i', src[cs:k - 1], cs)); j = k; b = j; continue
        if src[j] == '\\': j += 2; continue
        if src.startswith(q, j):
            parts.append(('t', src[b:j])); return j + len(q), parts, ml
        if not ml and src[j] == '\n':
            raise ValueError('unterminated literal at %d' % i)
        j += 1

EXCL_BEFORE = re.compile(r'''(
    systemImage:|systemName:|Image\(|NSImage\(|named:|forKey:|\bkey:|custom\(|identifier:|Identifier\(|
    accessibilityIdentifier\(|verbatim:|\blog\w*\.\w+\(|logger\.\w+\(|Logger\(|print\(|fatalError\(|precondition\w*\(|
    assert\w*\(|@available|NSPredicate|sql:|execute\(|withExtension:|ofType:|forResource:|appending\(path:|
    URL\(string:|URL\(filePath:|filePath:|environment\[|UserDefaults|AppStorage\(|SceneStorage\(|Notification\.Name\(|
    hasPrefix\(|hasSuffix\(|\.contains\(|\.id\(|\bid:|source:|entityType:|action:|rawValue|split\(|
    replacingOccurrences\(|components\(|range\(of:|Regex\(|dateFormat|subsystem:|category:|signpost|
    \bL\(|Selector\(|NSClassFromString\(|className|fileName:|pathExtension|UTType\(|setValue\(|value\(forKey|
    Calendar\(identifier|TimeZone\(identifier|Locale\(identifier|localeIdentifier|kind:|\bcode:|\bdomain:|
    \bscheme:|\bhost:|\bpath:|header|Header\(|httpMethod|addValue\(|mimeType|argument|executableURL|\bsuite:|
    accessibilityIdentifier:|\.tag\(|makeKey|testing|keyPath|\bcase\s+[\w.]+\s*=\s*|
    titleKey|\bevent:|eventName|\bfield:|column\(|\bcolumn:|\btable:|\bcoding:|CodingKeys
)\s*$''', re.X)

SQL = re.compile(r'\b(AS|LIKE|ESCAPE|WHEN|THEN|CASE|END|SELECT|FROM|WHERE|IS NULL|IS NOT NULL|AND|OR|COLLATE|ASC|DESC|JOIN|EXISTS|ORDER BY|GROUP BY|INSERT|UPDATE|DELETE|VALUES|NOCASE|LIMIT|COUNT)\b')
ACCENT = re.compile(r'[À-ÿ]')

def natural(text):
    t = re.sub(r'\{\d+\}', '§', text)
    t = re.sub(r'\\[nt"\\]', ' ', t)
    if not re.search(r'[A-Za-zÀ-ÿ]', t): return False
    if SQL.search(t): return False
    if re.search(r'https?://|www\.|\.swift\b|\.png\b|\.mp4\b|\.json\b|[a-z][A-Z][a-z]+[A-Z]', t): return False
    if re.fullmatch(r'\s*[%\w.:/\-]*%[\w.\-]*\s*', t): return False  # format specifiers only
    if re.search(r'\b[a-z]+[A-Z]\w*\.\w+', t): return False
    if ' ' not in t.strip() and re.search(r'\w\.\w', t): return False
    if STRICT[0] and ' ' not in t.strip() and not ACCENT.search(t): return False
    if ACCENT.search(t): return True
    words = re.findall(r'[A-Za-zÀ-ÿ]+', t)
    lw = [w.lower() for w in words]
    if ' ' in t.strip() and any(w in PT_STOP for w in lw): return True
    if STRICT[0] and not any(w in PT_WORDS for w in lw if len(w) > 2): return False
    if ' ' in t.strip() and any(len(w) >= 2 for w in words):
        # dotted identifiers with spaces are rare; reject things like "a.b c.d"
        if re.fullmatch(r'[\w.\-]+(\s+[\w.\-]+)*', t.strip()) and '.' in t and not t.strip().endswith('.'):
            return False
        return True
    s = t.strip(' :…?!.,;()')
    if re.fullmatch(r'[A-ZÀ-Ý][a-zà-ÿ]+(-[a-zà-ÿ]+)?', s): return True
    if TERNARY[0] and re.fullmatch(r'[a-zà-ÿ]{2,}', s) and s in PT_WORDS: return True
    return False

TERNARY = [False]
STRICT = [False]

PT_WORDS = set()
PT_STOP = set('de da do das dos em no na nos nas para pra com não um uma uns umas que os as ao aos se por sem mais já está são é ou mas como quando onde isso este esta esse essa aqui hoje sua seu suas seus você nada tudo cada ainda só'.split())

def interp_arg(code):
    code = code.strip()
    m = re.match(r'^(.*?),\s*format:\s*(.+)$', code, re.S)
    if m: return '(%s).format(%s)' % (m.group(2), m.group(1))
    m = re.match(r'^(.*?),\s*specifier:\s*(.+)$', code, re.S)
    if m: return 'String(format: %s, %s)' % (m.group(2), m.group(1))
    return code

report = []

def transform(src, path, base, line_of):
    out = []; i = 0; n = len(src)
    while i < n:
        c = src[i]
        if src.startswith('//', i):
            j = src.find('\n', i); j = n if j == -1 else j
            out.append(src[i:j]); i = j; continue
        if src.startswith('/*', i):
            j = src.find('*/', i) + 2; out.append(src[i:j]); i = j; continue
        if c == '#' and re.match(r'#+"', src[i:i + 8]):
            m = re.match(r'(#+)("""|")', src[i:]); close = m.group(2) + m.group(1)
            j = src.find(close, i + len(m.group(0))) + len(close); out.append(src[i:j]); i = j; continue
        if c == '"':
            end, parts, ml = scan_literal(src, i)
            original = src[i:end]
            if ml:
                out.append(original); i = end; continue
            # rebuild with transformed interpolations
            template = ''; args = []; rebuilt = '"'
            for p in parts:
                if p[0] == 't':
                    template += p[1]; rebuilt += p[1]
                else:
                    inner = transform(p[1], path, base + p[2], line_of)
                    args.append(interp_arg(inner)); template += '{%d}' % len(args)
                    rebuilt += '\\(' + inner + ')'
            rebuilt += '"'
            line_start = src.rfind('\n', 0, i) + 1
            before = src[line_start:i]
            # swift-format may break the line right after "L(" or another call, so exclusions look past the break.
            context = src[src.rfind('\n', 0, len(src[:i].rstrip())) + 1:i]
            after = src[end:end + 3]
            loc = '%s:%d' % (path, line_of(base + i))
            TERNARY[0] = bool(re.search(r'(\?\s*|\bcase\s[^:]*:\s*|default:\s*|": |append\(|return |Text\(|value: |\(\s*|, )$', before) or re.match(r'\s+:\s', src[end:end+3]) or (re.search(r'\s:\s*$', before) and '?' in before))
            if src[end:end+1] == ':' or re.match(r'\s*case\s[^:]*$', before) and re.match(r'\s*[:,]', src[end:end+2]):
                out.append(rebuilt); i = end; continue
            wrap = (natural(template) and not EXCL_BEFORE.search(context)
                    and not (before.rstrip().endswith('[') and after.lstrip().startswith(']'))
                    and loc not in SKIP_LINES and template not in SKIP_STRINGS
                    and '{}' not in template)
            if wrap:
                if args:
                    out.append('L("%s", %s)' % (template, ', '.join(args)))
                else:
                    out.append('L(%s)' % rebuilt)
                report.append((template, loc))
            else:
                out.append(rebuilt)
            i = end; continue
        out.append(c); i += 1
    return ''.join(out)

def main():
    args = sys.argv[1:]
    dry = '--dry' in args; args = [a for a in args if a != '--dry']
    rep = args[0]; files = args[1:]
    wl = os.path.join(os.path.dirname(__file__), 'ptwords.txt')
    if os.path.exists(wl): PT_WORDS.update(open(wl).read().split())
    for f in files:
        src = open(f, encoding='utf8').read()
        STRICT[0] = '/ShizumiStore/' in f
        nl = [k for k, ch in enumerate(src) if ch == '\n']
        import bisect
        line_of = lambda pos: bisect.bisect_right(nl, pos - 1) + 1
        try:
            new = transform(src, f, 0, line_of)
        except Exception as e:
            print('ERR', f, e); continue
        if new != src and not dry:
            open(f, 'w', encoding='utf8').write(new)
    json.dump(report, open(rep, 'w'), ensure_ascii=False, indent=0)
    print(len(report), 'wrapped,', len(set(t for t, _ in report)), 'unique')

main()
