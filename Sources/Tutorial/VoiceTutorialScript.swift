import Foundation

/// What the voice typing tutorial shows at each moment: which keys are down,
/// whether the indicator is up, and which words have appeared.
///
/// Pure: a time in, a frame out. The view draws frames and owns nothing else, so
/// the story the animation tells is tested without a window, and a still frame
/// for Reduce Motion is just a frame at a chosen time.
struct VoiceTutorialScript: Equatable {
    /// One way of dictating, played once.
    struct Scene: Equatable {
        enum Kind: Equatable {
            /// The keys go down and stay down while the words appear.
            case hold
            /// The keys are pressed and let go; pressed again at the end.
            case tap
        }

        var kind: Kind
        /// The shortcut's keycaps, as set on this Mac.
        var keycaps: [String]
        var caption: String
    }

    struct Frame: Equatable {
        var sceneIndex: Int
        var scene: Scene
        var keysDown: Bool
        var indicatorVisible: Bool
        /// 0 to 1, for the level meter.
        var level: Double
        /// Words that have settled.
        var committed: [String]
        /// The word still forming, drawn underlined.
        var tentative: String?
        /// 0 to 1: the whole scene fading in at its start and out at its end.
        var opacity: Double
    }

    /// A short sentence, in the order it is heard: "I am speaking in Bangla".
    static let words = ["আমি", "বাংলায়", "কথা", "বলছি"]

    static let sceneLength: TimeInterval = 6.4
    private static let pressAt: TimeInterval = 0.7
    private static let tapLength: TimeInterval = 0.28
    private static let indicatorAt: TimeInterval = 0.85
    private static let firstWordAt: TimeInterval = 1.45
    private static let wordEvery: TimeInterval = 0.65
    private static let stopAt: TimeInterval = 4.35
    private static let fade: TimeInterval = 0.35

    var scenes: [Scene]

    /// The scenes for the shortcuts as they are set: one chord for both gives a
    /// hold scene and a tap scene on the same keys; separate shortcuts give one
    /// scene each; a shortcut that is cleared or paused gives none.
    init(status: VoiceShortcutStatus) {
        var scenes: [Scene] = []
        if let both = status.combined {
            scenes.append(Scene(kind: .hold, keycaps: both.keycaps, caption: "Hold \(both.displayString) while you speak"))
            scenes.append(Scene(kind: .tap, keycaps: both.keycaps, caption: "Or tap \(both.displayString) to start, and again to stop"))
        } else {
            if let hold = status.hold.usable {
                scenes.append(Scene(kind: .hold, keycaps: hold.keycaps, caption: "Hold \(hold.displayString) while you speak"))
            }
            if let toggle = status.toggle.usable {
                let lead = scenes.isEmpty ? "Press" : "Or press"
                scenes.append(Scene(kind: .tap, keycaps: toggle.keycaps,
                                    caption: "\(lead) \(toggle.displayString) to start, and again to stop"))
            }
        }
        self.scenes = scenes
    }

    var length: TimeInterval { Double(scenes.count) * Self.sceneLength }

    /// The frame at `time`, looping. Nil when there is no usable shortcut to show.
    func frame(at time: TimeInterval) -> Frame? {
        guard !scenes.isEmpty else { return nil }
        let looped = time.truncatingRemainder(dividingBy: length)
        let position = looped < 0 ? looped + length : looped
        let index = min(Int(position / Self.sceneLength), scenes.count - 1)
        let t = position - Double(index) * Self.sceneLength
        let scene = scenes[index]

        let keysDown: Bool
        switch scene.kind {
        case .hold:
            keysDown = t >= Self.pressAt && t < Self.stopAt
        case .tap:
            keysDown = (t >= Self.pressAt && t < Self.pressAt + Self.tapLength)
                || (t >= Self.stopAt && t < Self.stopAt + Self.tapLength)
        }
        let listening = t >= Self.indicatorAt && t < Self.stopAt + 0.15

        var committed: [String] = []
        var tentative: String?
        if t >= Self.firstWordAt {
            let shown = min(Self.words.count, Int((t - Self.firstWordAt) / Self.wordEvery) + 1)
            if t >= Self.stopAt + 0.15 {
                // Stopped: everything heard is ordinary text now.
                committed = Array(Self.words.prefix(shown))
            } else {
                committed = Array(Self.words.prefix(shown - 1))
                tentative = Self.words[shown - 1]
            }
        }

        // A voice, roughly: louder as each word lands, never quite still.
        var level = 0.0
        if listening, t >= Self.firstWordAt - 0.2, t < Self.stopAt {
            let syllable = abs(sin((t - Self.firstWordAt) * .pi / Self.wordEvery * 2))
            level = 0.25 + 0.6 * syllable + 0.15 * abs(sin(t * 23))
        }

        let opacity = min(1, t / Self.fade, (Self.sceneLength - t) / Self.fade)
        return Frame(sceneIndex: index, scene: scene, keysDown: keysDown, indicatorVisible: listening,
                     level: min(1, level), committed: committed, tentative: tentative, opacity: max(0, opacity))
    }

    /// The frame shown when nothing may move: mid-sentence in the first scene,
    /// with the keys down, the indicator up and words on the line.
    var stillFrame: Frame? {
        guard var frame = frame(at: Self.firstWordAt + Self.wordEvery * 2.5) else { return nil }
        frame.keysDown = true
        frame.opacity = 1
        return frame
    }
}
