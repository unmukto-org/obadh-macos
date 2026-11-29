# Voice typing

Offline Bangla dictation in the input method, from 1.2. Speech is recognized on
the Mac; audio and text never leave it. The recognizer and the model are the ones
obadh-ios ships (see its `docs/voice-typing.md` for how the model was chosen and
measured). What is different on macOS is everything around them: an input method
can use the microphone itself, so there is no trip to an app, and the text goes
into the field while the user speaks.

## Using it

Voice typing is off until it is turned on, in Settings or on the installer's last
screen. Then, while Obadh is the selected input source:

| | Default | |
| --- | --- | --- |
| Hold to talk | Right Option | Hold the key, speak, let go. |
| Start and stop | ⌃⌥V | Press once, speak, press again. |

The input menu also has Start Voice Typing, which needs no shortcut.

Words appear as they are recognized. Settled words are ordinary text; the word
still forming is underlined, like a word being typed, and may change. An indicator
by the caret shows Starting, then Listening with a level meter.

Hands-free (after ⌃⌥V or the menu item):

- `.` `,` `?` `!` `;` `:` `-` `(` `)` `"` place that mark after the words spoken
  so far. The full stop gives the daari, as it does when typing. Backspace takes
  back the last mark.
- Return finishes, the same as the shortcut.
- Escape stops and drops the underlined word. Words already in stay.
- Any other key ends the dictation, keeping what was heard, and then does what
  it always does. That includes shortcuts such as ⌘S.
- Eight seconds without a voice ends it.

While a key is held to talk, any other key ends the dictation at once and is not
swallowed, so ⌥←, ⌥⌫ and the rest keep working.

Leaving the field or switching apps ends a dictation and keeps its text.

## Why only while Obadh is active

An input method receives key events and a text client from InputMethodKit only
while it is the selected input source. Two designs follow.

| | Works while Obadh is active (built) | Works system-wide (not built) |
| --- | --- | --- |
| Shortcut capture | The events IMK already delivers | A `CGEventTap` or a Carbon hotkey |
| Permission | Microphone only | Microphone, plus Accessibility or Input Monitoring |
| Can take keys from other apps | No. A key Obadh does not use goes on to the app | Yes. A registered hotkey is taken from every app |
| Writing the text | The IMK client: insert and marked text | Synthetic key events or Accessibility, per app |
| Where the text goes | The field Obadh is composing in | Whatever has focus, in any input source |

The first is what is built. The dictation is Bangla text, written through the same
client that typed text goes through, so Obadh being the active source is already
the situation in which it is wanted. It costs no second permission, and it cannot
fight another app for a shortcut: Obadh sees a key only when the system has not
already taken it, and passes on every key it does not use. The price is that
someone typing in English must switch to Obadh before dictating Bangla.

What IMK delivers shapes the shortcuts:

- Key downs and modifier changes arrive (`recognizedEvents` asks for
  `flagsChanged` only while voice typing is on and a hold shortcut can use it; with
  voice typing off the input method receives exactly what it always did).
- Key ups do not arrive. So a hold is released by a modifier: either the lone
  modifier key that is the shortcut, or one of the modifiers of a chord. Hold to
  talk therefore needs ⌃, ⌥ or ⌘ in it, and the recorder says so.
- A release can be lost (focus moved mid-hold). While a hold is active the
  modifier state is polled every 100 ms from `NSEvent.modifierFlags`, which needs
  no permission, and a field that deactivates ends its dictation.

A lone modifier key must stay down, alone, for 180 ms before it counts as a hold
(`VoiceShortcutMachine`). Pressing Option on the way to ⌥← puts the arrow well
inside that window, so the microphone never opens for an ordinary combination. A
second modifier, a key, or a mouse button down in that window cancels the hold.

## The defaults, and why

Constraints: nothing macOS acts on, nothing a text field acts on, nothing a
Bangla typist presses while typing, and as little overlap with other tools as can
be known.

What already sits on the obvious keys:

- macOS Dictation: the microphone key, or a double press of Control, Globe or a
  Command key (chosen in Keyboard settings).
- Globe (Fn): input sources, emoji or Dictation, by setting. Bangla typists use
  it, or ⌃Space, to switch to and from Obadh.
- ⌃Space and ⌃⌥Space: previous and next input source. ⌘Space: Spotlight.
  ⌥⌘Space: Finder search. ⌃⌘Space: emoji. Holding ⌘Space: Siri.
- ⌥Space: a non-breaking space, and the default toggle of superwhisper.
- Wispr Flow: hold Fn to talk, Fn Space hands-free; on a keyboard without Fn it
  falls back to Control with Option.
- Rectangle and similar window managers: ⌃⌥ with the arrows and with letters,
  E, F, G and T among them.

**Hold to talk: Right Option.** Holding a modifier key is what dictation tools
have taught people to expect. Fn is the usual choice and the one key Obadh cannot
take: macOS acts on it, and Obadh users switch input sources with it. Of the
others, Right Option is the least used modifier key on a Mac keyboard; macOS does
nothing on it alone; and unlike a Command key it does not begin ⌘Tab or ⌘Space,
which the system takes before an input method sees the second key. With Obadh
active, Option combinations are for moving and deleting by word, which the 180 ms
rule leaves alone.

**Start and stop: ⌃⌥V**, V for voice. ⌃⌥ with a letter is outside the menu
shortcut space (⌘, ⇧⌘, ⌥⌘) and outside the text system's Control keys. Of the
⌃⌥ letters, V is not one found in a window manager's defaults. It is not in
`com.apple.symbolichotkeys`, stock or on the Mac this was built on.

Tested by `theDefaultsConflictWithNothingOnAStockMac`, and checked by hand against
the real preferences of the Mac this was built on (two input sources, ⌃Space and
⌃⌥Space enabled, no App Shortcuts): no conflict for either.

Voice typing itself defaults to off. A new way to switch the microphone on should
be chosen, not found by holding a key. This is one constant,
`VoiceSettings.defaultEnabled`.

## Shortcuts that cannot be overridden

The configuration is Obadh's own: `voiceTypingEnabled`, `voiceToggleShortcut`
and `voiceHoldShortcut` in the input method's preferences
(`org.unmukto.inputmethod.obadh`). A shortcut is stored by key code, with the
character it printed kept for display, and is written in exactly one place: the
recorder in Settings, after it has passed validation. Nothing else writes it. A
shortcut never set follows the default; one cleared in the recorder stays cleared.

`VoiceShortcutValidator` refuses a shortcut that:

| Reason | Examples |
| --- | --- |
| types text or moves the caret (no ⌃ or ⌘ in it, unless a function key) | A, ⇧A, ⌥A, ⌥Space, ⌥← |
| is in the menu shortcut space | anything with ⌘, ⇧⌘ or ⌥⌘: ⌘C, ⌘V, ⌘Z, ⇧⌘Z, ⌥⌘V |
| has a fixed meaning in macOS or the text system | ⌃A ⌃E ⌃K and the other Cocoa text keys, with or without ⇧; ⌃Tab; ⌃⌘Space; ⌃⌘F; ⌃⌘Q; ⌥⇧⌘V |
| Obadh uses itself | ⌃N, ⌃P (suggestions) |
| is an enabled row of Keyboard Shortcuts settings | ⌃Space, ⌃⌥Space, ⌃↑, ⌃←, F11, ⌃F2 |
| the user gave to a menu command or a service | App Shortcuts (`NSUserKeyEquivalents`), `pbs` services |
| is the other voice shortcut | |
| is a modifier key that cannot be held | Shift, Caps Lock, Globe, Left Command |
| macOS acts on when pressed twice | Control, if Dictation is set to "Press Control Twice" |
| could never be released | a hold chord with no ⌃ ⌥ or ⌘ |

The whole ⌘, ⇧⌘ and ⌥⌘ space is refused because Obadh cannot read another
app's menus; staying out is the only way not to take a menu shortcut silently.

System shortcuts are read from `com.apple.symbolichotkeys`. That file holds only
the rows a user has touched, and often only their on or off state, so the stock
shortcut and state of each row comes from a table in the validator and the file
overrides it. A stock row the user turned off is free; one they moved conflicts at
its new keys. Reading these preferences needs no permission.

In the recorder a refused shortcut is not saved. The reason is shown, the recorder
stays open, and what was set stays set.

Later changes are handled without touching the stored shortcut:

- The system's shortcuts are read again when a text field becomes active (at most
  every five seconds) and when the Settings window comes forward.
- If something now collides, Obadh stops acting on that shortcut, so the keys go
  to whatever took them. Settings shows which shortcut is paused and why, and the
  input menu gains Voice Shortcut Conflict…, which opens Settings.
- When the collision goes away, the shortcut works again as it was.

What Obadh cannot know: shortcuts that other apps define in their own menus or
register as global hotkeys. It reads no other app's state. Keeping to ⌃⌥ and
similar combinations, and refusing the menu space outright, is the mitigation. If
another app has registered the same global hotkey, macOS gives it the key first
and Obadh simply never sees it.

## Microphone permission

The process that records is the input method, `/Library/Input Methods/Obadh.app`,
so the permission is asked for and listed under its name, বাংলা (অবাধ), in System
Settings > Privacy & Security > Microphone. Its Info.plist has
`NSMicrophoneUsageDescription`, and it is signed with
`Config/ObadhInputMethod.entitlements`, which adds
`com.apple.security.device.audio-input` (required under the hardened runtime).
The installer and Obadh Updater are signed without it, and `scripts/package.sh`
fails a release in which that is not so.

Nothing is asked at install or when the switch is turned on. The first time a
voice shortcut is used:

1. The indicator shows "Allow the microphone to use voice typing" and macOS puts
   up its prompt. The prompt takes focus, so no dictation starts behind it.
2. Allow: the indicator says so, and the next press starts dictating.
3. Don't Allow: the indicator says Obadh cannot use the microphone; clicking it
   opens the Microphone list. Settings has the same button.

Settings shows the state (Allowed, Allow…, or Open Privacy Settings…) and can ask
ahead of time.

## Privacy

- Audio is never written to disk and never sent anywhere. The input method links
  no network code (`scripts/package.sh` checks the binary), with or without voice
  typing.
- The microphone opens when a dictation starts and closes when it ends. Between
  dictations nothing is captured; there is no pre-roll buffer.
- During a dictation the audio is held in a ring buffer in memory. It is zeroed
  and the model is freed when the dictation ends.
- No voice typing in password fields. macOS takes input methods out of a secure
  field, and Obadh also refuses when the frontmost app holds secure input.
- The log (`subsystem == "org.unmukto.obadh"`, category `voice`) records starts,
  stops, durations and failures. Never text, never audio.

## Text insertion

`VoiceTranscriptBuilder` (shared with iOS) splits each hypothesis into committed
words and a tentative tail: the last word is held back, a word commits once two
consecutive hypotheses agree on it, and a pause or the end commits everything.
`VoiceDraftReconciler` (shared) turns that into "replace the tail with newly
committed text plus the new tail". On iOS the tail is document text that has to
be found and verified before it is rewritten. On macOS it is the client's marked
text, which the host owns, so `VoiceMarkedTextPlan` reduces each step to one
`insertText` (the newly committed words) and one `setMarkedText` (the tail).
Committed text is never touched again.

Spacing follows the reconciler: a space before the dictation only when the caret
follows a word. That needs the host to say what precedes the caret; a host that
will not gets no guessed space. Dictated text ends without a space, as on iOS, so
a mark typed next attaches to it. The first word typed straight after a dictation
is given a space, if the host confirms the caret is still at the end of the
dictated text.

`VoicePhraseArbiter` is copied for parity. macOS has no second-pass recognizer, so
it only ever returns the streaming text.

Stopping: the shortcut, Return, or releasing the hold key lets the microphone run
for 0.45 s more (the post-roll, so the last word is whole), then recognizes to
the end and commits. A key, a commit from the host, or losing the field cannot
wait for that and commit what is on screen at once. If the recognizer has not
answered four seconds after a stop, what is on screen is committed.

## Model and runtime

| | |
| --- | --- |
| Model | `alphacep/vosk-model-small-streaming-bn` 0.60, Zipformer2 streaming transducer, int8 encoder and joiner, float decoder. Apache-2.0. |
| Files | `Resources/ObadhModels/voice/bn-streaming/`, 28.6 MB, the same bytes obadh-ios downloads. Only `manifest.json`, `LICENSE.txt` and `NOTICE.txt` are in git. |
| Runtime | sherpa-onnx 1.13.8 with ONNX Runtime 1.28.2, CPU, 2 threads |
| Decoding | Greedy search, as on iOS. Beam search rewrites words already shown; no macOS measurement gave a reason to differ. |

The model ships inside the input method, so users download nothing and the
installer's signature covers it. The model files are not in git:
`scripts/fetch-voice-model.sh` takes them from the release obadh-ios uses
(`voice-model-bn-streaming-int8-1`) and moves a file into place only after its size
and SHA-256 match `manifest.json`.
`scripts/verify-voice-model.sh` checks every file's size and SHA-256 against
`manifest.json` on each build (a build phase), `scripts/package.sh` checks the
built bundle again, and a test pins the same values obadh-ios pins in
`VoiceModelCatalog.json`. `LICENSE.txt` and `NOTICE.txt` travel with the files.

`scripts/build-sherpa-onnx.sh` builds the runtime from source at a pinned tag and
commit, as a universal static library (arm64 and x86_64, macOS 15), with text to
speech and speaker diarization compiled out. Upstream's prebuilt libraries include
TTS, which links eSpeak NG (GPL-3.0-or-later); Obadh's build has none of it, and
the script fails if a trace of it reaches the archive. ONNX Runtime is pinned by
checksum. The library and each component it carries (kaldi-native-fbank, KISS
FFT, kaldi-decoder, kaldifst, OpenFst, simple-sentencepiece, JSON for Modern C++,
Eigen) are in the acknowledgements, with the model.

A fresh recognizer is loaded for each dictation and freed when it ends, as on
iOS. Loading takes about a quarter of a second, during which audio is buffered,
so no speech is lost; in exchange the input method, which runs for the whole
login session, holds no model between dictations.

## Shared copies

`Sources/Voice/Shared/` is copied from obadh-ios, the way `Sources/Engine/` is.
Change them there first.

| File | From obadh-ios | Changes |
| --- | --- | --- |
| `VoiceAudioRing.swift` | `Shared/Sources/Voice/` | none |
| `VoiceTranscript.swift` | `Shared/Sources/Voice/` | none |
| `VoicePunctuation.swift` | `Shared/Sources/Voice/` | none |
| `VoicePhraseArbiter.swift` | `Shared/Sources/Voice/` | none |
| `VoiceDraftReconciler.swift` | `Shared/Sources/Voice/` | `VoiceDraftWriter` removed (it edits an iOS document proxy) |
| `SherpaRecognizers.swift` | `ObadhApp/Sources/Voice/` | none |
| `VoiceRecognitionPipeline.swift` | `ObadhApp/Sources/Voice/` | none |
| `VoiceSessionTypes.swift` | parts of `VoiceSessionProtocol.swift` and `VoiceSessionDependencies.swift` | only the types the files above need |

`VoiceAudioCapture.swift` is adapted from the iOS file of the same name: the same
tap, converter and device-change handling, without the audio session and the
shared level page.

## Measurements

`Obadh --voice-benchmark <folder of WAV files>` runs the bundled model through
`VoiceRecognitionPipeline` in the input method's own executable, one fresh
pipeline per clip as a dictation has, and prints the figures. It reads files only.

Release build, hardened runtime, Apple M3 Max, macOS 27.0. Sixteen synthetic
clips, 57 s of audio (eight Wikipedia sentences, eight casual messages).

| | arm64 | x86_64 under Rosetta |
| --- | --- | --- |
| Model load | 0.26 s (0.29 s the first time) | 0.46 s |
| CPU to load | 0.28 s | 0.48 s |
| Real-time factor, fed as fast as it will go | 0.017 | 0.032 |
| CPU while listening, fed at the speed of speech | 19% of one core | 24% |
| First text after speech starts | 0.74 s median, 1.4 s worst | 0.75 s, 1.5 s |
| Stop to final text, after the post-roll | 0.04 s median, 0.06 s worst | 0.06 s, 0.08 s |
| Memory in use, idle | 4 MB | 4 MB |
| Footprint, peak while dictating | 126 MB (68 to 157 MB across runs) | not comparable under Rosetta |
| Memory in use after a dictation | 6 MB | 19 MB |

The first-text figure is the model's: it emits after about 0.64 s of audio. The
user-visible stop takes the 0.45 s post-roll plus the last row but one.

After a dictation the recognizer's memory is freed (6 MB in use), but the
process's footprint stays near 85 MB for a while: the system allocator keeps the
emptied pages until macOS reclaims them. Sixty further dictations did not grow it.

Not measured: a real Intel Mac, and the same figures inside a running, installed
input method (the benchmark is the same binary, started from the command line).

Size. The input method grows from 17 MB to 81 MB installed: 28.6 MB of model and
about 36 MB of ONNX Runtime and sherpa-onnx for two architectures. An unsigned
package built from this branch is 46.2 MB against 8.8 MB, and a compressed disk
image about 46.9 MB against 10.3 MB. An update downloads the package. A release
strips local symbols from the input method, which saves 17 MB; the dSYM in the
build products keeps them.

## Tests

`xcodebuild -scheme Obadh test CODE_SIGNING_ALLOWED=NO`. No test opens the
microphone: `VoiceAudioCapture.start()` refuses under XCTest, and the session
tests use a fake capture.

- `VoiceShortcutMachineTests`: toggle, hold, a hold cancelled by a key before and
  after it starts, chords, lost releases, left and right keys, the recorder's
  capture.
- `VoiceShortcutValidatorTests`: every refusal above, against made-up
  `AppleSymbolicHotKeys`, App Shortcuts and services, including moved, disabled,
  partial and malformed entries.
- `VoiceShortcutTests`: storage, defaults, and that a conflict never rewrites what
  is stored.
- `VoiceTypingCoordinatorTests`: a dictation end to end with fakes: text and
  marked text, spacing, punctuation, permission, secure fields, failures, silence,
  focus, conflicts appearing and going.
- `VoiceSettingsModelTests`: the recorder refuses and stores nothing; the real
  controller with voice typing on and off.
- `VoicePipelineFileTests`: the bundled model's hashes; silence and a tone give no
  words; WAV files decoded through the real model and pipeline, with a word error
  bound and a check that committed text only ever grows. The WAV tests use
  `~/Dev/obadh-voice-models/eval/tts200` and are skipped when it is absent.

## Checks on an installed build

These need the real input method and cannot be automated here.

1. Install, open Settings from the input menu, turn Voice typing on. The section
   shows both shortcuts and Microphone: Allow….
2. In TextEdit with Obadh selected, hold Right Option for a second. macOS asks for
   the microphone, naming বাংলা (অবাধ). Allow. The indicator says the microphone is
   allowed.
3. Hold Right Option and speak a sentence. The indicator appears under the caret
   (Starting, then Listening with a moving meter), the orange dot appears in the
   menu bar, words appear with the last one underlined, and releasing commits the
   rest within about half a second. The orange dot goes.
4. Press ⌃⌥V, speak, press `.`, speak, press ⌃⌥V. The daari lands after the first
   sentence.
5. Tap Right Option quickly: nothing happens. Press ⌥← and ⌥⌫ with the right
   Option key: they work and the microphone does not open.
6. While dictating hands-free: Escape drops the underlined word; typing a letter
   ends the dictation and the letter is typed, spaced from the dictated text;
   switching apps ends it and keeps the text.
7. Repeat step 3 in Safari or Chrome (a textarea), VS Code, and Slack or Discord.
   Watch the underlined tail (it begins with a space), the indicator's position,
   and whether a leading space appears after an existing word.
8. Focus a password field (a web login form): Obadh is not the active source
   there, and the shortcuts do nothing.
9. In Settings, record ⌘C, ⌃Space and a plain letter for Start and stop: each is
   refused with its reason. Record ⌃⌥D: accepted, and it works at once.
10. In System Settings > Keyboard > Keyboard Shortcuts > Input Sources, set
    "Select next source" to the voice toggle. Back in a text field, the toggle no
    longer starts voice typing; Obadh's Settings shows it paused and the input
    menu shows Voice Shortcut Conflict…. Restore the system shortcut: it works
    again, unchanged.
11. Deny the microphone (System Settings > Privacy & Security > Microphone), then
    use a shortcut: the indicator says so and a click opens the list.
12. Input menu > Start Voice Typing starts a hands-free dictation; the item reads
    Stop Voice Typing while it runs.
13. With voice typing off, confirm typing is unchanged and Right Option does
    nothing.

## Open items

- Everything in the list above. In particular: that IMK delivers `flagsChanged`
  with the modifier's key code in every host (Squirrel relies on the same), that
  the microphone prompt appears for a background-only process and names the input
  method, that a click reaches the indicator, and how hosts draw marked text that
  begins with a space.
- A real Intel Mac.
- Accuracy is the model's, measured in obadh-ios: about 20% word error on read
  Indian Bangla, 27% on read Bangladeshi Bangla, and weaker on casual speech and
  English loanwords.
- Only Bangla. English spoken mid-sentence is transcribed as Bangla sounds.
