# Code

## Structure

- `ShizumiCore` is pure domain: no GRDB, no SwiftUI, no network, no clock of its own. Pass the date in.
- `ShizumiStore` owns the database and every outside service. Views never open a connection.
- `ShizumiApp` holds screens and their models. Rules that can be wrong live in the core, where a test reaches them.
- `ShizumiDesign` holds tokens and components. Look there before drawing a new one.
- Portal: a page reads client data only through `src/lib/access.ts`; a route accepts only what `src/lib/schemas.ts`
  allows.

Write the smallest change that solves the problem. No option nobody sets, no protocol with one implementation unless a
test needs the seam, no helper called once. Match the names and the shape of the code around it, and do not reformat
what you did not change.

## Comments

Most lines need none. A comment earns its place with something the code cannot show: a constraint, a protocol rule, a
platform trap, a unit, an invariant, the reason behind an odd-looking line.

| Leave out | Because |
|---|---|
| `// Loop over the tasks` | The next line says it. |
| `// Step 1`, `// Step 2` | The order is in the code. |
| `// ===== HELPERS =====`, emoji, capitals | Decoration. |
| `// End of function` | The brace says it. |
| `// TODO: improve this`, `// for now`, `// later we can…` | Plans do not live here. |
| `// Changed on 12/03 because…` | That is what `git log` is for. |
| `/// Returns the total.` on `func total()` | It repeats the signature. |

Keep it to a line, two when there are two facts. State a limit as a fact ("Reads at most 1000 rows"), not as a promise
to lift it.

## Errors and data

- An error reaches the person in words they can act on, or the log when they cannot. Never an empty `catch`.
- No placeholder that looks real. If a value is unknown, say it is unknown.
- Every write that a person can regret has an undo or a confirmation.
- Never log content: ids and counts only.

## Database migrations

- Mac: a new migration, in order, in the `Migrations+…` file of its subject. A published migration never changes, and
  neither does its identifier.
- Portal: `npm run db:generate` from `src/db/schema.ts`. Commit the generated SQL and its snapshot.

## Tests

- A bug fix comes with the test that failed before it.
- Test behaviour through the public surface. The name of a test reads as a sentence about the product.
- Data is invented and obviously so: "Ana", "Acme", `example.com`. No network, no accounts, no Keychain, no calendars.
- A new portal route or page that shows client data comes with an isolation test.
- Never skip or loosen a test to get a green run.

## Before you hand it over

- [ ] Built, linted and tested, with the commands you ran.
- [ ] Nothing unused left behind: code, files, imports, texts.
- [ ] Each comment says something the code does not.
- [ ] Failure, empty and slow cases were tried, not only the good one.
