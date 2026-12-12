# Vocabulary

The engine, obadh-ios, and this app's interface name the same things differently.
The differences are deliberate. This is the mapping, and the reasoning, so nobody
"fixes" one side into agreement with the other.

## What the engine means

From `obadh.h` (C ABI 4) and the engine README:

| Term | Meaning |
| --- | --- |
| literal | the deterministic transliteration of a word's keys, Roman to Bangla, no model (`obadh_transliterate_keys`) |
| candidate | one word offered for the word currently being typed |
| rank | every candidate once, best first, in the order the ranker and obadh-lm give in the context of the text before the word (`obadh_session_rank`) |
| gate list | the generator's own corrections in its own order, which `rank` also returns, for an app's decision to replace (`obadh_model_detailed`) |
| next words | words offered after committed text, with no word being typed (`obadh_session_suggest`) |

`rank` and next words are different calls at different times: one while a word
is being typed, the other when none is.

## What this app calls them

| Layer | Engine | This app's code | This app's interface |
| --- | --- | --- | --- |
| Roman to Bangla | literal, `obadh_transliterate_keys` | `literal(forKeys:)` | not shown |
| alternatives for the word being typed | candidates, `obadh_session_rank` | `Candidate*` | Suggestions |
| applying one without being asked | the gate list plus a client gate | `AutoInsertGate` | Autocorrect |
| next word | `obadh_session_suggest` | not built | not shown |

## Drift 1: the interface says suggestions, the engine says candidates

"Candidate" is InputMethodKit's word (`IMKCandidates`,
`IMKInputController.candidates(_:)`) and the engine's word. It is also jargon
that means nothing to someone typing Bangla, so the interface says
"suggestions".

The cost of that choice is a collision: the engine already uses "suggest" for
next words (`obadh_session_suggest`). **"Show suggestions" in this app has
nothing to do with next words.** It shows alternative spellings for the word
being typed, all of them from the engine's ranking. This app does not offer next
words at all.

The engine's word is kept everywhere it is not shown to a user:

- Type names (`CandidateBarView`, `CandidatePlacement`, `CandidateSelection`),
  because they sit directly on IMK, which uses the same word.
- `UserDefaults` keys (`candidateBarEnabled`, `candidateCount`). Renaming a
  stored key only orphans what users already have set.
- All of `Sources/Engine`, which is shared with obadh-ios and mirrors the C ABI
  one to one. That layer never drifts.

## Drift 2: the Autocorrect section is only half of the word layer

This one is easier to trip over. In the engine, one call answers for the word
being typed, and it feeds both features in this app:

- the bar of alternatives, through the ranked candidates of `obadh_session_rank`
- auto-insert, through the gate list of the same answer plus `AutoInsertGate`

The interface splits them across two sections, and names only the second one
"Autocorrect". So turning off "Correct spelling automatically" does **not** turn
off the corrections. The bar keeps showing the ranked candidates, because that
switch governs only whether a correction is applied without being asked.

The split is right for a person using it. "Suggestions" is what gets offered,
"Autocorrect" is what happens without asking, and those are the two things a
user actually chooses between. It is wrong as a description of the engine, which
is why it is written down here.

## obadh-ios drifts differently

obadh-ios calls its bar `SuggestionBarView`. There, "suggestion" is a genuine
umbrella: one bar shows corrections for the word being typed **and** next
words, because iOS ships both.

On macOS the bar only ever shows active-word candidates, so the same word covers
less ground. Do not assume a term carries the same scope across the two clients.
