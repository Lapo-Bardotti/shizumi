# Writing

For everything a person reads: the interface, the documentation, release notes, commit messages.

## Say the thing

- Start with the fact or the action. No "In today's world", no "Let's dive in", no announcement of what comes next.
- Use the plain word: "use", not "leverage"; "shows", not "showcases". Drop "seamless", "powerful", "robust",
  "effortless", "elevate", "unlock".
- Be specific. "Backs up everything to a folder you choose" beats "Your data, always safe".
- Name who acts: "The Mac sends the report", not "The report is sent".
- Claim only what can be checked. No invented numbers, quotes, users or guarantees.

## Rhythm

- Lists have as many items as there are things to list, not always three.
- Avoid "not just X, but Y", rows of dramatic short sentences, and a closing line that repeats the paragraph.
- No em dashes; use a comma, a colon or a full stop. No emoji. No capitals for emphasis.

## Interface texts

- A button says what happens: "Delete project", not "OK" or "Confirm".
- An error says what happened and what to do, without blame and without a code alone.
- An empty state says what will appear there and how to add the first one.
- Same thing, same word, on every screen.
- Sentence case for titles and buttons.
- Mac texts go through `L()` and need their English line: see [Languages](../development/languages.md).

## Documentation

- Write for someone who has just cloned the repository. Commands can be pasted as they are.
- Describe what exists. If it is not in the code, it is not in the documentation.
- Correct the text when the code changes, in the same pull request.

## Release notes

- What changed for the person using it, one line each, most useful first. No internal names.
