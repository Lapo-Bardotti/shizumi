"""Hand fixes applied after wrap.py. Idempotent."""
import re
def edit(p, f):
    s = open(p).read(); n = f(s)
    if n != s: open(p, 'w').write(n)
def json_values(s):
    out = s.split('\n')
    for i, l in enumerate(out):
        if re.search(r'"\w+": L\(|"requires": \[L\(', l):
            out[i] = re.sub(r'(?<![.\w])L\(("(?:[^"\\]|\\.)*")\)', r'.string(L(\1))', l)
    return '\n'.join(out)
edit('Sources/ShizumiStore/AssistantToolHost.swift', json_values)
edit('Sources/ShizumiApp/Assistant/AssistantModel.swift', lambda s: re.sub(
    r'("(?:title|reason)": )L\(("(?:[^"\\]|\\.)*")\)', r'\1.string(L(\2))', s))
# A log message is an OSLogMessage, never interface text.
edit('Sources/ShizumiApp/ShizumiScenes.swift', lambda s: s.replace(
    'L("bootstrap failed: {1}", String(describing: error), privacy: .public)',
    '"bootstrap failed: \\(String(describing: error), privacy: .public)"'))
edit('Sources/ShizumiApp/RootView.swift', lambda s: s.replace('var title: LocalizedStringKey {', 'var title: String {'))
for p in ['CustomizeSidebarView', 'SettingsView', 'DestinationView', 'ShizumiScenes', 'SidebarView']:
    edit('Sources/ShizumiApp/%s.swift' % p, lambda s: re.sub(r'LocalizedStringKey\(([a-z.]*title)\)', r'\1', s))
def profile(s):
    if 'item(L("Idioma da saudação"))' not in s: return s
    a = s.index('                    line\n                    item(L("Idioma da saudação")) {')
    b = s.index('                    line\n                    item(L("Neste Mac desde"))')
    return s[:a] + s[b:]
edit('Sources/ShizumiApp/ProfileSettings.swift', profile)
def onboarding(s):
    if 'SZSelect(L("Idioma da saudação")' in s:
        a = s.index('                SZSelect(L("Idioma da saudação")'); b = s.index('                SZSelect(L("Aparência")')
        s = s[:a] + s[b:]
    s = s.replace('$0.languageCode = language.rawValue', '$0.languageCode = AppLanguage.current.rawValue')
    s = s.replace('    @State private var language = GreetingLanguage.portuguese\n', '')
    return s.replace('SZSelect("IA",', 'SZSelect(L("IA"),')
edit('Sources/ShizumiApp/OnboardingView.swift', onboarding)
edit('Sources/ShizumiApp/SettingsView.swift', lambda s: s.replace('SZSelect("IA", selection: value', 'SZSelect(L("IA"), selection: value'))
edit('Sources/ShizumiApp/AuditTimeline.swift', lambda s: s.replace('case .assistant: "IA"\n', 'case .assistant: L("IA")\n'))
edit('Sources/ShizumiApp/Home/HomeModel.swift', lambda s: s.replace(
    'public var language: GreetingLanguage { GreetingLanguage(code: workspace.languageCode) }',
    '/// The greeting speaks the interface language, which follows the macOS language.\n    public var language: GreetingLanguage { GreetingLanguage(code: AppLanguage.current.rawValue) }'))
def snaps(s):
    if 'name: "home-english"' not in s: return s
    a = s.index('            SnapshotScene(\n                name: "home-english"'); b = s.index('            SnapshotScene(\n                name: "home-no-scene"')
    return s[:a] + s[b:]
edit('Sources/ShizumiApp/Snapshots.swift', snaps)
edit('Sources/ShizumiApp/ProfileSettings.swift', lambda s: s.replace('locale: Locale(identifier: "pt_BR"), timeZone: .current', 'locale: .current, timeZone: .current'))
edit('Sources/ShizumiCore/Assistant/Companion.swift', lambda s: s.replace('.month(.abbreviated).locale(Locale(identifier: "pt_BR")))', '.month(.abbreviated).locale(.current))'))
# Every file that calls L imports the module that defines it.
import subprocess, os
for p in subprocess.check_output(['grep', '-rlE', r'(^|[^\w.])L\("|(^|[^\w.])L\($', 'Sources', '--include=*.swift']).decode().split():
    if p.startswith('Sources/ShizumiLocalization'): continue
    s = open(p).read()
    if 'import ShizumiLocalization' in s: continue
    lines = s.split('\n'); last = max(i for i, l in enumerate(lines) if l.startswith('import ') or l.startswith('@testable import') or l.startswith('@preconcurrency import'))
    lines.insert(last + 1, 'import ShizumiLocalization')
    # keep imports sorted the way swift-format likes: just re-sort the contiguous import block
    first = min(i for i, l in enumerate(lines) if l.startswith('import '))
    block = lines[first:last + 2]
    if all(l.startswith('import ') for l in block): lines[first:last + 2] = sorted(block)
    open(p, 'w').write('\n'.join(lines))
# Literals that are identifiers or machine-read columns, never interface text.
NEVER = ['tags', 'https', 'http', 'github.', 'github', 'portal.', 'radar.', 'item', 'design', 'calendar.', 'report.']
for p in subprocess.check_output(['grep', '-rlE', r'L\("', 'Sources', '--include=*.swift']).decode().split():
    def unwrap(s):
        for w in NEVER:
            s = s.replace('L("%s")' % w, '"%s"' % w)
        return s
    edit(p, unwrap)
def unwrap_lines(path, markers):
    def f(s):
        out = s.split('\n')
        for i, l in enumerate(out):
            if any(m in l for m in markers):
                out[i] = re.sub(r'(?<![.\w])L\(("(?:[^"\\]|\\.)*")\)', r'\1', l)
        return '\n'.join(out)
    edit(path, f)
# CSV headers and row kinds stay as they are, so spreadsheets and scripts keep reading them.
unwrap_lines('Sources/ShizumiCore/Projects/ProjectExporter.swift', ['"numero"', '"entregavel"'])
unwrap_lines('Sources/ShizumiCore/Finance/FinanceExport.swift', ['"descricao"', '"observacao"', 'payment.receivedDay.iso', 'refund.day.iso'])
def wrap_words(path, words):
    def f(s):
        for w in words:
            s = re.sub(r'(?<![\w(])"%s"' % re.escape(w), 'L("%s")' % w, s)
        return s
    edit(path, f)
wrap_words('Sources/ShizumiApp/AuditTimeline.swift', ['restaurado', 'capturado', 'vinculado', 'desvinculado', 'desconectado', 'convidado', 'versionado', 'replanejado', 'ativado'])
wrap_words('Sources/ShizumiApp/GitHub/GitHubLabels.swift', ['integrado', 'comentou'])
edit('Sources/ShizumiCore/Foundation/ProfileCard.swift', lambda s: s.replace(
    '        return "\\(noun.word) \\(noun.isFeminine ? adjective.feminine : adjective.masculine)"\n',
    '        let chosen = noun.isFeminine ? adjective.feminine : adjective.masculine\n'
    '        // English puts the adjective first: "Quiet River", where Portuguese says "Rio Quieto".\n'
    '        return AppLanguage.current == .english ? "\\(chosen) \\(noun.word)" : "\\(noun.word) \\(chosen)"\n'))
# Demo data is translated, so the screenshot scenes look tasks up by their full translated title.
def snapshot_lookups(s):
    s = s.replace('$0.task.title.hasPrefix("Layout")', '$0.task.title == L("Layout da página inicial")')
    s = s.replace('$0.task.title.hasPrefix("Formulário")', '$0.task.title == L("Formulário de contato")')
    s = s.replace('$0.name.hasPrefix("Livro")', '$0.name.hasPrefix(L("Livro"))')
    for w in ['fotos', 'aditivo', 'agendamento']:
        s = s.replace('searchText = "%s"' % w, 'searchText = L("%s")' % w)
    return s
for p in ['Snapshots', 'Snapshots+Projects', 'Snapshots+Assistant']:
    edit('Sources/ShizumiApp/%s.swift' % p, snapshot_lookups)
