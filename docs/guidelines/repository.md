# Repository

## What belongs here

What someone needs to build, run, test, deploy, use or contribute to Shizumi as it is now.

| Belongs | Does not belong |
|---|---|
| How to run the portal | Why the portal was conceived |
| What a route accepts and answers | The requirement it fulfils, by number or by name |
| "Reads at most 1000 rows" | "Add paging later" |
| Release notes of a published version | What the next version will bring |
| A guide to the components | Mood boards, personas, competitors, brand strategy |
| The reason a line looks odd | The history of a decision |
| "Ana", "Acme", `example.com` | Real people, clients, companies, addresses |
| "the server" | The hosting tool, its address or its settings |

This holds for files, comments, tests, screenshots, commit messages, branch names, issues, pull requests and logs. A
file that was committed and then deleted is still public, so it is checked before the commit, not after.

Working documents live outside the repository. Do not add them to `.gitignore` here either: the names alone tell the
story.

## The check

`make check` runs [`scripts/check-repository.py`](../../scripts/check-repository.py). It refuses:

- documentation files that are not on its list, so each new one is a deliberate choice;
- office, design and diagram files, and file or folder names used for product documents;
- comments and documentation that talk about plans, decisions or requirements;
- emails, home folder paths and links to private sessions;
- commit messages with any of these, or with co-author and session lines;
- commit subjects outside Conventional Commits or longer than 72 characters, and a `feat` or `fix` with no body;
- pull requests with any of these in the title or the description, with a section of the template missing or empty, or
  with a `feat` or `fix` commit of another scope than the title.

`make hooks` makes Git run it before each commit. CI runs it on every push and pull request, and again when the title or
the description of a pull request is edited. To also block words of your own that must not be published, write them one
per line in `.git/private-words`, which Git never uploads.

When the check is wrong, reword the text. Change the script only when the rule itself is wrong, and say so in the pull
request.

## Where files go

| Folder | What goes in it |
|---|---|
| `app/` | The Mac app: `Sources`, `Tests`, `Resources` and its `scripts` |
| `portal/` | The client portal |
| `updates/` | The update service |
| `site/` | The static site |
| `docs/` | Every guide. The root has only `README.md` and `AGENTS.md` |
| `scripts/` | Checks of the repository itself |
| `.github/` | CI and templates |

The README of a service stays in its folder. Name files for their subject, in English, in lower case with hyphens
(Swift files follow their type). No `misc`, `new`, `old`, `final` or dates in a name.

## Commits and pull requests

- One subject per branch and per pull request, from `main`.
- [Conventional Commits](https://www.conventionalcommits.org/): `feat(schedule): …`, `fix(portal): …`, `docs: …`.
- The message says what changed and the effect it has, in plain prose. No `Co-Authored-By`, session or "Requested by"
  lines.
- The pull request fills in every section of the template. Its title and description become the commit on `main`, so
  they follow the same rules. A change that crosses modules has no scope in its title.
- Author commits with your GitHub `noreply` address.
