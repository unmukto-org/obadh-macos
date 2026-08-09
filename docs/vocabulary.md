# Vocabulary

The engine, obadh-ios, and this app's interface name the same things differently.
The differences are deliberate. This is the mapping, and the reasoning, so nobody
"fixes" one side into agreement with the other.

## What the engine means

From `obadh.h` and the engine README:

| Term | Meaning |
| --- | --- |
| `transliterate` | the deterministic core, Roman to Bangla, no lexicon |
| candidate | one ranked lexicon word for the word currently being typed |
| autocorrect | the active-word layer that produces those candidates (`obadh_autocorrect_*`) |
| autosuggest | the next-word layer above already committed text (`obadh_autosuggest_*`) |

The engine README is explicit that autosuggest "does not run while a Roman token
is active and does not replace active-word autocorrect". Autocorrect and
autosuggest are different layers operating at different times.

One engine symbol cuts across that split: `obadh_compose_suggestions` takes the
**autocorrect** handle and returns candidates for the **active** word, despite
being named "suggestions". That is where the collision described below starts.

## What this app calls them

| Layer | Engine | This app's code | This app's interface |
| --- | --- | --- | --- |
| Roman to Bangla | `transliterate` | `transliterate` | not shown |
| alternatives for the word being typed | candidates, `compose_suggestions` | `Candidate*` | Suggestions |
| applying one without being asked | `suggest_detailed` plus a client gate | `AutoInsertGate` | Autocorrect |
| next word | `autosuggest` | not built | not shown |

## Drift 1: the interface says suggestions, the engine says candidates

"Candidate" is InputMethodKit's word (`IMKCandidates`,
`IMKInputController.candidates(_:)`) and the engine's word. It is also jargon
that means nothing to someone typing Bangla, so the interface says
"suggestions".

The cost of that choice is a collision: the engine already uses "suggest" for
autosuggest, which is next-word prediction. **"Show suggestions" in this app has
nothing to do with autosuggest.** It shows alternative spellings for the word
being typed, all of them from the autocorrect layer. This app does not ship
autosuggest at all, and `BundledArtifactTests` pins that absence.

The engine's word is kept everywhere it is not shown to a user:

- Type names (`CandidateBarView`, `CandidatePlacement`, `CandidateSelection`),
  because they sit directly on IMK, which uses the same word.
- `UserDefaults` keys (`candidateBarEnabled`, `candidateCount`). Renaming a
  stored key only orphans what users already have set.
- All of `Sources/Engine`, which is shared with obadh-ios and mirrors the C ABI
  one to one. That layer never drifts.

## Drift 2: the Autocorrect section is only half the autocorrect layer

This one is easier to trip over. In the engine, autocorrect is the whole
active-word layer, and it feeds both features in this app:

- the bar of alternatives, through `compose_suggestions`
- auto-insert, through `suggest_detailed` plus `AutoInsertGate`

The interface splits them across two sections, and names only the second one
"Autocorrect". So turning off "Correct spelling automatically" does **not** turn
off autocorrect. The bar keeps showing autocorrect candidates, because that
switch governs only whether a correction is applied without being asked.

The split is right for a person using it. "Suggestions" is what gets offered,
"Autocorrect" is what happens without asking, and those are the two things a
user actually chooses between. It is wrong as a description of the engine, which
is why it is written down here.

## obadh-ios drifts differently

obadh-ios calls its bar `SuggestionBarView`, and `KeyboardSuggestion.Source` is
`{deterministic, autocorrect, autosuggest}`. There, "suggestion" is a genuine
umbrella: one bar shows active-word corrections **and** next-word predictions,
because iOS ships both.

On macOS the bar only ever shows active-word candidates, so the same word covers
less ground. Do not assume a term carries the same scope across the two clients.
