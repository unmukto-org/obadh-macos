# Voice typing

Offline Bangla dictation in the input method, from 1.2. Speech is recognized on
the Mac; audio and text never leave it. The recognizer and the model are the ones
obadh-ios ships. The model has its own repository,
https://github.com/unmukto-org/obadh-speech, with the code that builds, verifies
and evaluates it; its `docs/clients.md` is the contract a client keeps. What is different on macOS is everything around them: an input method
can use the microphone itself, so there is no trip to an app, and the text goes
into the field while the user speaks.

## Using it

Voice typing is on unless it is turned off, in Settings or on the installer's last
screen. While Obadh is the selected input source, one shortcut does both things:

| | Default | |
| --- | --- | --- |
| Start and stop | Tap ⌃⌥V | Press and let go, speak, press again. |
| Hold to talk | Hold ⌃⌥V | Keep it down, speak, let go of ⌃ or ⌥. |

Listening starts when V goes down, in both cases. What the press turns out to be
only decides how it ends: with the modifiers let go inside 0.35 s it was a tap and
listening goes on until the next press; with them still down it is a hold and ends
when either comes up. The two can also be given different keys in Settings, and
then each key does one thing.

The input menu also has Start Voice Typing, which needs no shortcut.

Words appear as they are recognized. Settled words are ordinary text; the word
still forming is underlined, like a word being typed, and may change. An indicator
by the caret shows Starting, then Listening with a level meter. The microphone and
the meter are in Obadh's accent, the pair the installer and the wordmark use: the
deep blue #16506F on a light surface and the teal #3CBFBC on a dark one
(`BrandPalette.accent`), each about 7:1 against the menu material it sits on. A
problem is orange with a struck-through microphone or a lock, so it differs from
listening in shape as well as colour.

Hands-free (after a tap of ⌃⌥V or the menu item):

- `.` `,` `?` `!` `;` `:` `-` `(` `)` `"` place that mark after the words spoken
  so far. The full stop gives the daari, as it does when typing. Backspace takes
  back the last mark.
- Return finishes, the same as the shortcut.
- Escape stops and drops the underlined word. Words already in stay.
- Any other key ends the dictation, keeping what was heard, and then does what
  it always does. That includes shortcuts such as ⌘S.
- Eight seconds without a voice ends it.

While the shortcut is held to talk, any other key ends the dictation at once and
is not swallowed. V repeating under the held chord is swallowed and changes
nothing.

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
- Key ups do not arrive. So a hold is released by a modifier: one of the
  modifiers of a chord, or the lone modifier key that is the shortcut. Hold to
  talk therefore needs ⌃, ⌥ or ⌘ in it, and the recorder says so. It is also why
  tap and hold are told apart by the modifiers and not by V: when V comes up is
  never known.
- A release can be lost (focus moved mid-hold). While a hold is active the
  modifier state is polled every 100 ms from `NSEvent.modifierFlags`, which needs
  no permission, and a field that deactivates ends its dictation.

`VoiceShortcutMachine` turns those events into actions. For one chord that is both
shortcuts:

- The key down starts listening (`toggle`) and opens a tap window of 0.35 s.
- ⌃ or ⌥ released inside the window: a tap. Nothing more happens until the next
  press, which stops.
- Both still down when the window closes: `continueAsHold`. The dictation that the
  press started becomes a hold, and ends, with the usual post-roll, when either
  modifier comes up. Left and right keys are the same modifier: either ⌃ and
  either ⌥ count, and one side may replace the other mid-hold.
- V repeating is consumed in every state. A second press inside the window is a
  second toggle (start, then stop). Another key inside the window settles it as a
  tap and is then handled as any key during a hands-free dictation.

The 0.35 s is a compromise between two mistakes. Shorter, and a tap whose
modifiers linger becomes a hold that ends the moment they are let go, a dictation
that opens and closes at once. Longer, and a short hold becomes a tap that goes on
listening after the keys are up. The second is the less likely: the recognizer
needs about 0.64 s of audio before its first word, so nobody holds, says something
useful and lets go in under 0.35 s; a three-key chord pressed as a shortcut is let
go well inside it. It is one constant, `VoiceShortcutMachine.defaultTapWindow`,
and the log's `voice` category says which way each press went. It has not been
measured on people; see the checks below.

A lone modifier key, for someone who records one for Hold to talk, must stay down,
alone, for 180 ms before it counts as a hold (400 ms for a Command key, which
begins more shortcuts, some of which macOS takes before an input method sees the
second key). Pressing Option on the way to ⌥← puts the arrow well inside that
window, so the microphone never opens for an ordinary combination. A second
modifier, a key, or a mouse button down in that window cancels the hold. Nothing
listens during the wait.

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

**One chord for both.** Holding a key to talk is what dictation tools have taught
people to expect, and the usual key for it is a lone modifier. No lone modifier
suits a default. Fn is the one Obadh cannot take: macOS acts on it, and Obadh users
switch input sources with it. Right Option is the least used modifier key on a Mac
keyboard, and is missing from many keyboards (the 75% boards, among them).
Right Command is on more of them, but begins ⌘Tab and ⌘Space, which the system
takes before an input method sees the second key, so only a long wait before
listening could keep a hesitant shortcut from opening the microphone. Left
Control and Left Option are everywhere and are under ⌃Space and the word-wise
Option keys all day. A chord has none of these problems: it needs no particular
key, nothing else is typed through it, and it can start listening at the key down
because pressing it is already unambiguous. Using the same chord for both means
one thing to learn.

**⌃⌥V**, V for voice. ⌃⌥ with a letter is outside the menu
shortcut space (⌘, ⇧⌘, ⌥⌘) and outside the text system's Control keys. Of the
⌃⌥ letters, V is not one found in a window manager's defaults. It is not in
`com.apple.symbolichotkeys`, stock or on the Mac this was built on.

Tested by `theDefaultsConflictWithNothingOnAStockMac`, and checked by hand against
the real preferences of the Mac this was built on (two input sources, ⌃Space and
⌃⌥Space enabled, no App Shortcuts): no conflict.

Voice typing itself defaults to on (`VoiceSettings.defaultEnabled`). Being on
costs nothing until it is used: nothing listens, no model is loaded and macOS is
not asked for the microphone before the shortcut or the menu item is used
(`nothingTouchesTheMicrophoneUntilTheShortcutIsPressed`), and a three-key chord is
not pressed by accident. A choice already stored, off included, is kept. What
changes for someone who never uses it: the input method asks InputMethodKit for
modifier changes as well as key downs, and passes every one of them on.

## Introducing it

Someone who installs Obadh meets voice typing on the installer's last screen:
`VoiceTutorialView`, a short loop drawn in code. A line of text with a caret, the
indicator under it, words arriving with the last one underlined, and the
shortcut's keys below, going down and coming up. One scene holds the shortcut and
one taps it. The keys and captions are the shortcuts as set on that Mac
(`VoiceTutorialScript` builds the scenes from `VoiceShortcutStatus`), so an
update that keeps a chosen shortcut shows that one, and a shortcut macOS has since
taken is not shown as if it worked. With Reduce Motion on it is one still frame
with both captions. The screen also has the switch.

Someone whose Obadh updates itself from 1.1 never opens the installer, so the
input method tells them, once:

- `WhatsNew` keeps `whatsNewSeenVersion` in the input method's preferences. No
  version before 1.2 wrote it, so its absence cannot tell an update from a new
  install. What does: an earlier version leaves other keys there (its update
  check times, from the first activation on), and a new install has none when the
  input method is first activated. A new install is recorded as up to date on the
  spot. The installer records it too, as soon as its copy succeeds and again on
  its voice screen, so updating with the installer shows the tutorial there and
  nothing later.
- `WhatsNewPresenter` decides on the first activation after the input method
  starts, before anything else writes. If an announcement is owed it waits for a
  second in which Obadh is active and no word is being typed or dictated; each
  commit and each activation restarts the wait. It does not show while the
  installer or the updater is in front.
- What shows is a small card in the top right corner, a panel that cannot become
  key, so it takes no focus and no keystroke. It says how to start with the
  shortcuts as set, and has See How It Works (the tutorial in a window, with the
  switch and a button to Settings for the shortcut), Settings… and a close
  button. It stays until one of them is used.
- It is recorded as seen at the moment it appears, before it is drawn. It cannot
  appear twice, on this version or a later one.

Settings has How it works, which opens the same tutorial window at any time.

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
| is a modifier key that cannot be held | Shift, Caps Lock, Globe, Left Command |
| macOS acts on when pressed twice | Control, if Dictation is set to "Press Control Twice" |
| could never be released | a hold chord with no ⌃ ⌥ or ⌘ |

The two voice shortcuts may be the same chord. That is the default, and it is
checked for each role like any other shortcut. A double press that macOS acts on
is read from hotkey 164 of `com.apple.symbolichotkeys` in either form it has been
seen in: three parameters with no key, or type `modifier` with the flags first.
The second form is from other people's preference files, not from a Mac this was
tested on.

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

Nothing is asked at install, at an update, or because the switch is on. The first
time a voice shortcut is used:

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

A press while the last dictation is still finishing. Every press acts at once,
so nothing is queued and nothing is dropped. The old dictation hands over: its
microphone closes on that event, its recognizer is told to end at the audio it
has (which takes a few milliseconds, last words included), and it stays alive
only to write them. The new dictation opens the microphone and shows Starting on
the same event. The two share nothing: each has its own capture and recognizer
and is told apart by its id, the hardware is closed and opened in order on one
queue, and the new dictation writes nothing until the old one has written its
last word. That wait cannot be seen, because a new dictation has no text while
its microphone and model come up. An old dictation that has not finished writing
0.4 s after handing over ends with what it has shown. Before this, such a press
ended the old dictation on the spot and lost the words it had heard and not yet
shown.

Never more than two. There is one dictation with the microphone and at most one
before it writing its last words; a third press ends the oldest first. The
pipeline enforces the same for recognizers in memory, whatever calls it: a third
waits for one to be freed. Twenty presses 120 ms apart, each loading the model,
peaked at two recognizers, 95 to 123 MB of footprint (one dictation alone peaks
at 68 to 157 MB) and 3.0 s of CPU over 2.6 s.

A bounced key. A second key down of a shortcut within 50 ms of the last is the
key's contacts, not a person, and is swallowed.

## Reading the log

`/usr/bin/log show --last 10m --predicate 'subsystem == "org.unmukto.obadh"'`
(`log` alone is a zsh builtin). No line holds text or audio, only numbers.

- `dictation started (toggle) as dictation-7` and `dictation ended after 11.4s
  (the shortcut), 0 characters written, dictation-7`: every dictation, with what
  stopped it and how much it wrote.
- `first buffer 4096 frames at 44100 Hz, 1 ch, to 1486 samples`: what the
  hardware really delivers. `capture dropped N buffers` if any would not convert.
- `the shortcut is held (down for 0.35 s, past the 0.35 s tap window)` and `the
  held shortcut was let go 0.37 s after it was pressed`: whether a tap is being
  read as a hold. A let-go a few hundredths of a second past the window is a slow
  tap that started a dictation and ended it at once.
- `dictation-7 hands over to a new press` and `2 recognizers loaded`: a press
  during the last dictation's ending.
- `ignored a second press 12 ms after the last (key bounce)`.
- `unrecognized speech: 4.0 s of speech-level audio and no new text for 7.3 s
  (peak, rms, zero crossings, noise floor, chars so far, lag). Recognizer: N
  samples fed this dictation at rms R, stream took N samples in D decode steps,
  R resets, flushed as finished: false, stop requested: false`: a dictation that
  hears someone talking and writes nothing. It says whether audio reached the
  recognizer, whether it was decoded (about one decode step per 0.32 s of audio
  when healthy), and whether the stream had been closed. A voice has zero
  crossings near 0.05 to 0.15 per sample; hiss is toward 0.5, a hum or thumps
  near 0.

## Model and runtime

| | |
| --- | --- |
| Model | `alphacep/vosk-model-small-streaming-bn` 0.60, Zipformer2 streaming transducer, int8 encoder and joiner, float decoder. Apache-2.0. |
| Files | `Resources/ObadhModels/voice/bn-streaming/`, 28.6 MB, from obadh-speech's release `bn-streaming-int8-1`, the same bytes obadh-ios downloads. Only `manifest.json`, `LICENSE.txt` and `NOTICE.txt` are in git. |
| Runtime | sherpa-onnx 1.13.8 with ONNX Runtime 1.28.2, CPU, 2 threads |
| Decoding | Greedy search, as on iOS. Beam search rewrites words already shown; no macOS measurement gave a reason to differ. |

The model ships inside the input method, so users download nothing and the
installer's signature covers it. The model files are not in git:
`scripts/fetch-voice-model.sh` takes them from the public release
`bn-streaming-int8-1` of https://github.com/unmukto-org/obadh-speech and moves a file into place only after its size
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
Change them there first. obadh-ios lists the same files in its
`docs/voice-typing.md`, under "Shared with obadh-macos".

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

The stream's `activity` counts, the unrecognized-speech report and the limit of
two loaded recognizers were written here first (39db417). obadh-ios has them
from its branch `fix/voice-shared-sync`; until that is merged its main has the
older pipeline. The hand-over has its own form there: the keyboard names the
dictation it was still waiting for, and the app writes that one's words before
the new one's.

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
  capture. For the one chord: tap and hold, release of either modifier, key
  repeat, either side of the keyboard, a lost release inside and after the tap
  window, and the longer wait for a Command key.
- `VoiceShortcutValidatorTests`: every refusal above, against made-up
  `AppleSymbolicHotKeys`, App Shortcuts and services, including moved, disabled,
  partial and malformed entries; that one chord may be both shortcuts and is
  still checked against everything else.
- `VoiceShortcutTests`: storage, the defaults (on, one chord), and that a conflict
  never rewrites what is stored.
- `VoiceTypingCoordinatorTests`: a dictation end to end with fakes: text and
  marked text, spacing, punctuation, permission, secure fields, failures, silence,
  focus, conflicts appearing and going; a tap and a hold of the default chord;
  that nothing touches the microphone before the shortcut is pressed.
  A press during the last dictation's ending: it takes over at once, the old
  words go in first, the old one's time is bounded, and never more than two
  exist. A bounced key.
- `VoiceRapidRestartTests`: the real coordinator, the real pipeline and the
  bundled model in real time, with a replayed microphone that opens, closes and
  delivers on its own queue as the real one does. Dictations 0.3 and 0.87 s
  apart both write what they hear; a press inside the post-roll loses none of
  the old dictation's words (with the recognizer's text pinned 0.6 s late, so
  the words in flight are the same on every run); twenty rapid presses never
  load more than two recognizers, and print their memory and CPU. About 23 s.
- `VoiceSettingsModelTests`: the recorder refuses and stores nothing; the real
  controller with voice typing on and off.
- `VoiceTutorialTests`: the tutorial's frames for each arrangement of shortcuts,
  the accent's contrast in light and dark, and the indicator drawn into a bitmap
  (accent while listening, none of it in a problem). Run with
  `TEST_RUNNER_OBADH_SNAPSHOT_DIR=<folder>` to keep pictures of the indicator, the
  tutorial and the card in both appearances.
- `WhatsNewTests`: owed after an update, never on a new install, never twice,
  never mid-word.
- `VoicePipelineFileTests`: the bundled model's hashes; silence and a tone give no
  words; WAV files decoded through the real model and pipeline, with a word error
  bound and a check that committed text only ever grows; speech-level audio with
  no text is reported once, quiet and recognized speech are not. The WAV tests use
  `~/Dev/obadh-voice-models/eval/tts200` and are skipped when it is absent.

## Checks on an installed build

These need the real input method and cannot be automated here.

1. Install, open Settings from the input menu. Voice typing is on, both rows show
   ⌃⌥V (click Reset on a row that shows an older choice), the line under them reads
   "Tap ⌃⌥V to start and stop, or hold it while you speak.", and Microphone reads
   Allow…. Nothing has asked for the microphone yet.
2. In TextEdit with Obadh selected, tap ⌃⌥V. macOS asks for the microphone, naming
   বাংলা (অবাধ). Allow. The indicator says the microphone is allowed.
3. Hold ⌃⌥V and speak a sentence, keeping the keys down. The indicator appears
   under the caret at once (Starting, then Listening with a moving meter, in
   Obadh's blue in light appearance and teal in dark, never red), the orange dot
   appears in the menu bar, words appear with the last one underlined, no V is
   typed however long it is held, and letting go of either ⌃ or ⌥ commits the rest
   within about half a second. The orange dot goes. Repeat with the right-hand ⌃
   and ⌥ if the keyboard has them.
4. Tap ⌃⌥V and take the hands off. Listening goes on. Speak, press `.`, speak, tap
   ⌃⌥V. The daari lands after the first sentence.
5. Tap ⌃⌥V the way a shortcut is usually pressed, twenty times, slowly and fast.
   Each press should leave it listening. One that stops by itself as the keys come
   up was taken for a hold: `log stream --predicate 'subsystem ==
   "org.unmukto.obadh" AND category == "voice"'` says "the shortcut is held" for
   such a press, and `VoiceShortcutMachine.defaultTapWindow` is the number to
   raise.
6. While dictating hands-free: Escape drops the underlined word; typing a letter
   ends the dictation and the letter is typed, spaced from the dictated text;
   switching apps ends it and keeps the text.
7. Repeat step 3 in Safari or Chrome (a textarea), VS Code, and Slack or Discord.
   Watch the underlined tail (it begins with a space), the indicator's position,
   and whether a leading space appears after an existing word.
8. Focus a password field (a web login form): Obadh is not the active source
   there, and the shortcut does nothing.
9. In Settings, record ⌘C, ⌃Space and a plain letter for Start and stop: each is
   refused with its reason. Record ⌃⌥D: accepted, and it works at once, as a
   toggle only, while ⌃⌥V now only holds. Record ⌃⌥D for Hold to talk as well:
   accepted, and ⌃⌥D does both. Record Right Option for Hold to talk: held alone
   it talks, tapped it does nothing, and ⌥← with it still works.
10. In System Settings > Keyboard > Keyboard Shortcuts > Input Sources, set
    "Select next source" to the voice shortcut. Back in a text field, it no longer
    starts voice typing; Obadh's Settings shows it paused and the input menu shows
    Voice Shortcut Conflict…. Restore the system shortcut: it works again,
    unchanged.
11. Deny the microphone (System Settings > Privacy & Security > Microphone), then
    use the shortcut: the indicator says so, in orange, and a click opens the list.
12. Input menu > Start Voice Typing starts a hands-free dictation; the item reads
    Stop Voice Typing while it runs.
13. Turn voice typing off in Settings: typing is unchanged and ⌃⌥V does nothing.
14. Settings > How it works opens the tutorial window: the animation plays both
    scenes with this Mac's shortcut, the switch works, Change Shortcut… opens
    Settings. With Reduce Motion on (System Settings > Accessibility > Display) it
    is a still picture.
15. The announcement. `defaults delete org.unmukto.inputmethod.obadh
    whatsNewSeenVersion`, then quit the input method once (`killall Obadh`; not
    repeatedly, see updates.md) and click into a text field with Obadh selected.
    About a second after the click, with nothing being typed, a card appears at
    the top right. Typing goes on under it and it never takes focus. Start typing
    a word immediately after the click instead and it waits for the next pause.
    Close it, quit the input method again, click into a field: it does not come
    back. `defaults read org.unmukto.inputmethod.obadh whatsNewSeenVersion` prints
    the version.
16. If Dictation's shortcut can be changed without inconvenience: set it to
    "Press Right Command Key Twice" in System Settings > Keyboard > Dictation, and
    send the output of `defaults read com.apple.symbolichotkeys
    AppleSymbolicHotKeys | grep -A8 '164 ='`. Then record Right Command for Hold to
    talk in Obadh's Settings: it should be refused, naming Dictation. Set
    Dictation back.

## Open items

- One dictation on 2026-11-28 heard 11.4 s of speech-level audio and wrote
  nothing, 0.87 s after the one before it ended. Its cause is not known. Ruled
  out by test or by the system's own log: the coordinator and pipeline under
  quick restarts, the recognizer being created while another is destroyed (80
  cycles), the model on quiet, clipped, offset, chopped or mildly mis-timed
  audio, and the audio path (same device, formats and frame count as the healthy
  dictations around it). The `unrecognized speech` log line exists to settle it
  if it happens again.

- Everything in the list above. In particular: the tap window against real
  presses (step 5), that IMK delivers `flagsChanged` for ⌃ and ⌥ in every host
  (Squirrel relies on the same; a host that does not would leave a hold to the
  100 ms poll), that a click reaches the announcement card's buttons, that
  the microphone prompt appears for a background-only process and names the input
  method, that a click reaches the indicator, and how hosts draw marked text that
  begins with a space.
- A real Intel Mac.
- Accuracy is the model's, measured in obadh-ios: about 20% word error on read
  Indian Bangla, 27% on read Bangladeshi Bangla, and weaker on casual speech and
  English loanwords.
- Only Bangla. English spoken mid-sentence is transcribed as Bangla sounds.
