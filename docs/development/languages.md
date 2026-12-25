# Languages

The app follows the macOS language: English, or Brazilian Portuguese when the system is in Portuguese.
`POS_LANGUAGE=en` or `POS_LANGUAGE=pt-BR` forces one of them. The tests always run in Portuguese.

- Every text a person reads goes through `L("texto em português")`, from `ShizumiLocalization`. The key is the Portuguese
  text. With values, use numbered placeholders: `L("{1} tarefas em {2}", count, project)`.
- The translation lives in `app/scripts/localization/en/*.txt`, one `português => english` line per text. A text that is
  the same in both languages goes in `same.txt`, in the folder above.
- After changing a text, run `python3 app/scripts/localization/update.py`. It wraps new texts in `L()`, points out the
  ones with no English and generates `app/Sources/ShizumiLocalization/English+Table.swift`. With `--check` it only
  reports.
- `make snapshots` draws the screens in both languages, in `app/build/snapshots/en` and `app/build/snapshots/pt-BR`.
