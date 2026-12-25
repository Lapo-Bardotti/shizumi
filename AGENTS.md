# Working in this repository

Rules for people and for coding agents. The longer guides are in [`docs/`](docs/README.md).

## Never commit

This repository is public: files, commit messages, branch names, pull requests, comments and CI logs. These things do
not go into any of them, in any language, not even in a draft or for one commit:

1. **Product documents.** Specifications, requirements, decision records, research, meeting notes, brand strategy.
2. **Thoughts and plans.** Roadmaps, ideas, to-do lists, "coming soon", "for now", what a next version will bring, why
   the product was conceived the way it is. A comment says what the code does and the constraint behind it.
3. **Personal information.** Names, emails, phones, usernames, home folder paths, real clients or companies, who asked
   for the work, links to private chats, sessions or documents. Examples use "Ana", "Acme" and `example.com`.
4. **Infrastructure and secrets.** Keys, tokens, server addresses, private domains, the hosting tool. Say "the server".

If a task produces a document of this kind, keep it outside the repository. `make check` looks for them, the commit
hook (`make hooks`, once per clone) runs it before each commit, and CI runs it again. A passing check is not
permission: the rule is the list above. What belongs here and what does not, with examples:
[`docs/guidelines/repository.md`](docs/guidelines/repository.md).

## Language

English first: file and folder names, documentation, comments, commits, branches, issues and pull requests. Portuguese
stays where it is content: the app's `L()` texts and their tests, the click-through scripts, the client portal, the
pt-BR side of the site and `docs/README.pt-BR.md`.

## Before writing code

Read the guide of what you are about to change:

| Change | Read |
|---|---|
| Any code | [`docs/guidelines/code.md`](docs/guidelines/code.md) |
| A screen, a page, a component | [`docs/guidelines/interface.md`](docs/guidelines/interface.md) |
| Text a person reads | [`docs/guidelines/writing.md`](docs/guidelines/writing.md) |
| A new file or folder, a commit, a pull request | [`docs/guidelines/repository.md`](docs/guidelines/repository.md) |

## Always

- Mac app: Swift and SwiftUI, AppKit where needed, SQLite through GRDB. Portal: one Next.js application with
  PostgreSQL, Drizzle and better-auth. A change of stack starts with an issue.
- Private data stays on the Mac. What goes to the portal passes the server's allowlist, and the isolation tests pass
  before any real data.
- The assistant proposes, the engine validates, and the person confirms and can undo.
- Do not replace or generate the logo, the stone or the paintings.
- Report only commands you ran and results you saw.

## Commands

```sh
make build test lint     # Mac app
make check               # files and texts that must not be here
cd portal && npm run typecheck && npm test
```
