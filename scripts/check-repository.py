#!/usr/bin/env python3
"""Refuses what must not be in a public repository (docs/guidelines/repository.md).

    scripts/check-repository.py                    every tracked and staged file
    scripts/check-repository.py --staged           only what the next commit changes, as it is staged
    scripts/check-repository.py --message FILE     one commit message
    scripts/check-repository.py --commits RANGE    all files, plus the messages of those commits
    scripts/check-repository.py --pull-request RANGE    the pull request in $TITLE and $BODY, with those commits

Words of your own go one per line in .git/private-words, which never leaves the machine.
"""
import os
import re
import subprocess
import sys

# Every documentation file is here on purpose. A new one is a choice, not an accident.
DOCUMENTS = {
    "AGENTS.md",
    "README.md",
    "docs/CODE_OF_CONDUCT.md",
    "docs/CONTRIBUTING.md",
    "docs/README.md",
    "docs/README.pt-BR.md",
    "docs/SECURITY.md",
    "docs/development/app.md",
    "docs/development/languages.md",
    "docs/development/releasing.md",
    "docs/guidelines/README.md",
    "docs/guidelines/code.md",
    "docs/guidelines/interface.md",
    "docs/guidelines/repository.md",
    "docs/guidelines/writing.md",
    "docs/portal/api.md",
    "docs/portal/deploy.md",
    "portal/README.md",
    "updates/README.md",
    ".github/PULL_REQUEST_TEMPLATE.md",
}
# These name the forbidden things in order to forbid them.
EXPLAINS_THE_RULE = {
    "AGENTS.md",
    "docs/guidelines/code.md",
    "docs/guidelines/repository.md",
    "docs/guidelines/writing.md",
    ".github/PULL_REQUEST_TEMPLATE.md",
    "scripts/check-repository.py",
}

DOCUMENT = re.compile(r"\.(md|mdx|markdown|rst|adoc|org|rtf)$", re.I)
WORKING_FILE = re.compile(
    r"\.(docx?|odt|pages|pdf|pptx?|key|xlsx?|numbers|fig|sketch|xd|drawio|excalidraw|canvas|mmd|eml)$", re.I)
# Matched against each part of a path, split into words.
PRODUCT_NAME = re.compile(
    r"^(spec|specs|specification|specifications|decision|decisions|adr|adrs|rfc|rfcs|prd|roadmap|backlog|todo|todos|"
    r"plan|plans|planning|brainstorm|ideas|thoughts|vision|strategy|personas|wireframe|wireframes|moodboard|meeting|"
    r"meetings|decisoes|plano|planos|planejamento|ideias|especificacao|pensamentos|pendencias)$", re.I)
CODE_NAME = re.compile(r"\.(swift|ts|tsx|js|mjs|css|sql|py|sh)$", re.I)

PLANS = [
    (r"\b(TODO|FIXME|XXX|HACK)\b", "a to-do"),
    (r"\bfor now\b|\bcoming soon\b|\bstay tuned\b|\bnot (built|implemented|supported) yet\b", "a plan"),
    (r"\b(in|with) (a|the) (later|next|future) (release|version|phase|iteration)\b", "a plan"),
    (r"\b(will|can|could) (come|arrive|be added|be built|be replaced) (later|soon|next)\b", "a plan"),
    (r"\b(revisit|upgrade by|replace (this|it) (when|with .* when))\b", "a plan"),
    (r"\b(roadmap|user story|acceptance test plan|MVP)\b", "a product document"),
    (r"\b(por enquanto|em breve|na próxima versão|futuramente)\b", "a plan"),
    (r"\b(the|this|our|by) (spec|specification|PRD)\b", "a product document"),
    (r"\b(ADR|RFC|REQ|RF|RNF|NFR)-\d+", "a requirement or decision number"),
    (r"§", "a reference to a section of a document"),
    (r"\bwe (decided|chose|want|plan|considered)\b|\bthe owner (asked|decided|wants)\b", "a decision"),
]
PLANS = [(re.compile(p, 0 if p.startswith(r"\b(TODO") else re.I), what) for p, what in PLANS]

PRIVATE = [
    (re.compile(r"/Users/(?!ana\b|someone\b|you\b|Shared\b)[A-Za-z0-9._-]+|/home/(?!runner\b)[a-z][\w.-]+/", 0),
     "a home folder"),
    (re.compile(r"claude\.ai/(code|chat|share|project|artifact)|chatgpt\.com/(c|share)/|chat\.openai\.com/", re.I),
     "a link to a private session"),
    (re.compile(r"^(co-authored-by|claude-session|requested[- ]by|signed-off-by)\s*:", re.I), "a person or session line"),
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----[^.…\\\"'`]{40}"), "a private key"),
]
EMAIL = re.compile(r"(?<![\w.+@-])[A-Za-z0-9][\w.+-]*@((?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,})\b")
EMAIL_ALLOWED = re.compile(
    r"(^|\.)(example\.(com|org|net)|exemplo\.(com|com\.br)|example|test|invalid|local|noreply\.github\.com|shizumi\.app|api\.github\.com)$", re.I)

# Conventional Commits, as docs/guidelines/repository.md asks.
SUBJECT = re.compile(r"(?P<type>feat|fix|docs|refactor|perf|test|build|ci|chore|style|revert)(\((?P<scope>[a-z0-9-]+)\))?!?: \S.*")
SUBJECT_LENGTH = 72
# Git writes these itself.
AUTOMATIC = re.compile(r"(Merge |Revert \"|(fixup|squash|amend)! )")
# The history up to this commit is older than the rules on the shape of a message.
SHAPED_SINCE = "db61849d5ee9140e5137a4a9fdb0144e84aa0aee"
SECTIONS = ("What changes", "Why", "How it was checked", "Checklist")

COMMENT = {
    "slash": re.compile(r"(?:^|\s)//+(.*)|/\*(.*)|^\s*\*(.*)"),
    "hash": re.compile(r"(?:^|\s)#(.*)"),
    "dash": re.compile(r"(?:^|\s)--(.*)"),
    "markup": re.compile(r"<!--(.*)"),
}
STYLE = {
    ".swift": "slash", ".ts": "slash", ".tsx": "slash", ".js": "slash", ".mjs": "slash", ".css": "slash",
    ".jsonc": "slash", ".py": "hash", ".sh": "hash", ".yml": "hash", ".yaml": "hash", ".sql": "dash",
    ".html": "markup", ".plist": "markup",
}
BINARY = re.compile(r"\.(mp4|webp|png|jpe?g|ico|icns|caf|ttf|woff2?)$", re.I)
GENERATED = re.compile(r"(^|/)(package-lock\.json|Package\.resolved)$|^portal/drizzle/meta/|(^|/)(LICENSE|OFL\.txt)$")


def git(*arguments):
    return subprocess.run(["git", *arguments], check=True, capture_output=True).stdout


def private_words():
    path = os.path.join(git("rev-parse", "--git-common-dir").decode().strip(), "private-words")
    if not os.path.exists(path):
        return None
    words = [line.strip() for line in open(path, encoding="utf8") if line.strip()]
    return re.compile("|".join(r"(?<!\w)" + re.escape(word) + r"(?!\w)" for word in words), re.I) if words else None


def check_path(path):
    if (DOCUMENT.search(path) or path.startswith("docs/")) and path not in DOCUMENTS:
        yield "documentation that is not on the list in scripts/check-repository.py"
    if WORKING_FILE.search(path):
        yield "a working file, not source"
    if not CODE_NAME.search(path):
        for part in path.split("/"):
            if any(PRODUCT_NAME.match(word) for word in re.split(r"[^A-Za-z]+", part)):
                yield "a name used for product documents"
                break


def prose(path, line):
    """The part of a line that is a comment or documentation, or nothing."""
    extension = os.path.splitext(path)[1].lower()
    if DOCUMENT.search(path):
        return line
    name = os.path.basename(path)
    style = STYLE.get(extension) or ("hash" if name in ("Makefile", "Dockerfile", ".gitignore") else None)
    match = COMMENT[style].search(line) if style else None
    return next((group for group in match.groups() if group), "") if match else ""


def check_text(path, text, words, is_message=False):
    for number, line in enumerate(text.splitlines(), 1):
        # A minified line or an embedded picture is not prose; what is private is still looked for.
        if path not in EXPLAINS_THE_RULE and len(line) < 2000:
            written = line if is_message else prose(path, line)
            for pattern, what in PLANS:
                if written and pattern.search(written):
                    yield number, what
        if path != "scripts/check-repository.py":
            for pattern, what in PRIVATE:
                if pattern.search(line):
                    yield number, what
        for match in EMAIL.finditer(line):
            if not EMAIL_ALLOWED.search(match.group(1)):
                yield number, "an email address"
        if words and words.search(line):
            yield number, "a word from .git/private-words"


def check_subject(subject):
    # GitHub adds the number of the pull request when it squashes.
    subject = re.sub(r" \(#\d+\)$", "", subject)
    if not SUBJECT.fullmatch(subject):
        yield "not a Conventional Commits subject, like \"fix(portal): keep the session after a restart\""
    if len(subject) > SUBJECT_LENGTH:
        yield f"a subject longer than {SUBJECT_LENGTH} characters"


def check_shape(message):
    subject, _, body = message.strip().partition("\n")
    if AUTOMATIC.match(subject):
        return
    yield from check_subject(subject)
    if body and not body.startswith("\n"):
        yield "no blank line after the subject"
    if re.match(r"(feat|fix)\b", subject) and not body.strip():
        yield "a feat or fix with no body: say what changed and the effect it has"


def check_pull_request(title, body, subjects):
    for what in check_subject(title):
        yield f"title: {what}"
    # The hints of the template do not count as an answer.
    written = re.sub(r"<!--.*?-->", "", body.replace("\r\n", "\n"), flags=re.S)
    sections = dict(re.findall(r"^## (.+?)[ \t]*\n(.*?)(?=^## |\Z)", written + "\n", re.S | re.M))
    for name in SECTIONS:
        if not sections.get(name, "").strip():
            yield f"description: \"## {name}\" is missing or empty"
    match = SUBJECT.fullmatch(title)
    scope = match and match["scope"]
    for subject in subjects:
        other = SUBJECT.fullmatch(subject)
        if scope and other and other["type"] in ("feat", "fix") and other["scope"] not in (None, scope):
            yield f"\"{subject}\" is another subject: move it to its own pull request"


def files(staged):
    if staged:
        names = git("diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z")
    else:
        names = git("ls-files", "--cached", "-z")
    return [name for name in names.decode("utf8").split("\0") if name]


def main(arguments):
    problems = []
    words = private_words()
    if arguments[:1] == ["--message"]:
        # Git drops the lines that start with "#"; so does this.
        lines = open(arguments[1], encoding="utf8").read().split("# ------------------------ >8")[0].splitlines()
        text = "\n".join("" if line.startswith("#") else line for line in lines)
        problems += [f"commit message:{n}: {what}" for n, what in check_text("message", text, words, True)]
        problems += [f"commit message: {what}" for what in check_shape(text)]
    elif arguments[:1] == ["--pull-request"]:
        title, body = os.environ["TITLE"], os.environ["BODY"]
        subjects = git("log", "--no-merges", "--format=%s", arguments[1]).decode("utf8", "replace").splitlines()
        problems += [f"pull request title: {what}" for _, what in check_text("message", title, words, True)]
        problems += [f"pull request description:{n}: {what}" for n, what in check_text("message", body, words, True)]
        problems += [f"pull request {what}" for what in check_pull_request(title, body, subjects)]
    else:
        for path in files("--staged" in arguments):
            problems += [f"{path}: {what}" for what in check_path(path)]
            if words and words.search(path):
                problems.append(f"{path}: a word from .git/private-words")
            if BINARY.search(path) or GENERATED.search(path):
                continue
            data = git("show", f":{path}") if "--staged" in arguments else open(path, "rb").read()
            if b"\0" in data[:8000]:
                continue
            found = check_text(path, data.decode("utf8", "replace"), words)
            problems += [f"{path}:{number}: {what}" for number, what in found]
        if "--commits" in arguments:
            revisions = arguments[arguments.index("--commits") + 1]
            shaped = set(git("rev-list", "--no-merges", revisions, f"^{SHAPED_SINCE}").decode().split())
            for commit in git("rev-list", "--no-merges", revisions).decode().split():
                message = git("show", "-s", "--format=%B", commit).decode("utf8", "replace")
                problems += [f"commit {commit[:9]}:{n}: {what}" for n, what in check_text("message", message, words, True)]
                if commit in shaped:
                    problems += [f"commit {commit[:9]}: {what}" for what in check_shape(message)]
    for problem in problems:
        print(problem)
    if problems:
        print(f"\n{len(problems)} to fix. What may be here: docs/guidelines/repository.md", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    os.chdir(git("rev-parse", "--show-toplevel").decode().strip())
    sys.exit(main(sys.argv[1:]))
