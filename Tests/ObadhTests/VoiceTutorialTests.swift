import AppKit
import SwiftUI
import Testing

/// The tutorial's story, frame by frame, and the sentence that goes with it.
struct VoiceTutorialScriptTests {
    private let chord = VoiceSettings.defaultToggleShortcut
    private var defaults: VoiceShortcutStatus {
        .evaluate(toggle: VoiceSettings.defaultToggleShortcut, hold: VoiceSettings.defaultHoldShortcut,
                  system: .parse(symbolicHotKeys: nil))
    }
    private let length = VoiceTutorialScript.sceneLength

    @Test func theDefaultsGiveAHoldSceneAndATapSceneOnTheSameKeys() {
        let script = VoiceTutorialScript(status: defaults)
        #expect(script.scenes.map(\.kind) == [.hold, .tap])
        #expect(script.scenes.allSatisfy { $0.keycaps == ["⌃", "⌥", "V"] })
        #expect(script.scenes[0].caption == "Hold ⌃⌥V while you speak")
        #expect(script.scenes[1].caption == "Or tap ⌃⌥V to start, and again to stop")
        #expect(VoiceTutorialCopy.usage(defaults) == "Tap ⌃⌥V to start and stop, or hold it while you speak.")
    }

    /// Held: the keys stay down from the press until the words are in.
    @Test func inTheHoldSceneTheKeysStayDownWhileWordsAppear() throws {
        let script = VoiceTutorialScript(status: defaults)
        let before = try #require(script.frame(at: 0.3))
        #expect(!before.keysDown && !before.indicatorVisible && before.committed.isEmpty && before.tentative == nil)

        var wordsSeen = 0
        for step in stride(from: 1.0, through: 4.2, by: 0.1) {
            let frame = try #require(script.frame(at: step))
            #expect(frame.scene.kind == .hold)
            #expect(frame.keysDown, "at \(step)")
            #expect(frame.indicatorVisible, "at \(step)")
            // Words only ever accumulate, and the newest is the one underlined.
            let count = frame.committed.count + (frame.tentative == nil ? 0 : 1)
            #expect(count >= wordsSeen)
            wordsSeen = count
            #expect(frame.committed == Array(VoiceTutorialScript.words.prefix(frame.committed.count)))
        }
        #expect(wordsSeen == VoiceTutorialScript.words.count)

        let after = try #require(script.frame(at: 5.2))
        #expect(!after.keysDown && !after.indicatorVisible)
        #expect(after.committed == VoiceTutorialScript.words && after.tentative == nil)
    }

    /// Tapped: the keys come straight back up, listening goes on, and a second tap
    /// ends it.
    @Test func inTheTapSceneTheKeysAreLetGoAndPressedAgainToStop() throws {
        let script = VoiceTutorialScript(status: defaults)
        func frame(_ t: Double) throws -> VoiceTutorialScript.Frame { try #require(script.frame(at: length + t)) }
        #expect(try frame(0.8).keysDown)
        let listening = try frame(2.5)
        #expect(listening.scene.kind == .tap)
        #expect(!listening.keysDown, "hands off while speaking")
        #expect(listening.indicatorVisible)
        #expect(listening.tentative != nil)
        #expect(try frame(4.45).keysDown, "the second tap")
        let done = try frame(5.2)
        #expect(!done.keysDown && !done.indicatorVisible && done.tentative == nil)
        #expect(done.committed == VoiceTutorialScript.words)
    }

    @Test func itLoopsAndFadesBetweenScenes() throws {
        let script = VoiceTutorialScript(status: defaults)
        #expect(script.length == 2 * length)
        #expect(script.frame(at: 2 * length + 1) == script.frame(at: 1))
        #expect(try #require(script.frame(at: 0)).opacity == 0)
        #expect(try #require(script.frame(at: 3)).opacity == 1)
        #expect(try #require(script.frame(at: length - 0.01)).opacity < 0.1)
        for step in stride(from: 0.0, through: 2 * length, by: 0.05) {
            let frame = try #require(script.frame(at: step))
            #expect((0...1).contains(frame.level) && (0...1).contains(frame.opacity))
            if !frame.indicatorVisible { #expect(frame.level == 0) }
        }
    }

    /// Reduce Motion: one frame that shows the whole idea.
    @Test func theStillFrameShowsKeysDownTheIndicatorAndWords() throws {
        let frame = try #require(VoiceTutorialScript(status: defaults).stillFrame)
        #expect(frame.keysDown && frame.indicatorVisible && frame.opacity == 1)
        #expect(!frame.committed.isEmpty && frame.tentative != nil)
    }

    /// The scenes follow the shortcuts as they are set on this Mac.
    @Test func separateShortcutsGetASceneEach() {
        let stock = SystemShortcuts.parse(symbolicHotKeys: nil)
        let apart = VoiceShortcutStatus.evaluate(toggle: chord, hold: .modifier(.rightOption), system: stock)
        let script = VoiceTutorialScript(status: apart)
        #expect(script.scenes.map(\.kind) == [.hold, .tap])
        #expect(script.scenes[0].keycaps == ["Right ⌥"])
        #expect(script.scenes[0].caption == "Hold Right Option while you speak")
        #expect(script.scenes[1].caption == "Or press ⌃⌥V to start, and again to stop")
        #expect(VoiceTutorialCopy.usage(apart) == "Press ⌃⌥V to start and stop, or hold Right Option while you speak.")

        let toggleOnly = VoiceShortcutStatus.evaluate(toggle: chord, hold: nil, system: stock)
        #expect(VoiceTutorialScript(status: toggleOnly).scenes.map(\.caption) == ["Press ⌃⌥V to start, and again to stop"])
        #expect(VoiceTutorialCopy.usage(toggleOnly) == "Press ⌃⌥V to start and stop.")

        let holdOnly = VoiceShortcutStatus.evaluate(toggle: nil, hold: .modifier(.rightCommand), system: stock)
        #expect(VoiceTutorialScript(status: holdOnly).scenes.map(\.kind) == [.hold])
        #expect(VoiceTutorialCopy.usage(holdOnly) == "Hold Right Command while you speak.")
    }

    /// A shortcut macOS has taken is not taught as if it worked.
    @Test func aPausedOrClearedShortcutIsNotShown() {
        let stock = SystemShortcuts.parse(symbolicHotKeys: nil)
        let taken = VoiceShortcut.chord(Key.space, [.control, .option])
        let paused = VoiceShortcutStatus.evaluate(toggle: taken, hold: taken, system: stock)
        #expect(VoiceTutorialScript(status: paused).scenes.isEmpty)
        #expect(VoiceTutorialScript(status: paused).frame(at: 1) == nil)
        #expect(VoiceTutorialScript(status: paused).stillFrame == nil)
        #expect(VoiceTutorialCopy.usage(paused) == nil)
        let none = VoiceShortcutStatus.evaluate(toggle: nil, hold: nil, system: stock)
        #expect(VoiceTutorialScript(status: none).scenes.isEmpty)
    }
}

/// Obadh's accent, where the indicator and the tutorial use it.
@MainActor
struct BrandAccentTests {
    /// Roughly what the menu material comes out as over ordinary content, at its
    /// lightest and darkest in each appearance.
    private let lightSurfaces: [UInt32] = [0xFFFFFF, 0xF6F6F6, 0xE4E4E4]
    private let darkSurfaces: [UInt32] = [0x1E1E1E, 0x2A2A2A, 0x383838]

    /// 3:1 is WCAG's floor for a graphic that carries meaning. The accent clears
    /// 4.5:1, the floor for text, in both appearances.
    @Test func theAccentStandsOutInLightAndDark() {
        for surface in lightSurfaces {
            #expect(BrandPalette.contrast(BrandPalette.accentHex(dark: false), surface) >= 4.5)
        }
        for surface in darkSurfaces {
            #expect(BrandPalette.contrast(BrandPalette.accentHex(dark: true), surface) >= 4.5)
            #expect(BrandPalette.contrast(BrandPalette.accentHex(dark: true, highContrast: true), surface)
                    > BrandPalette.contrast(BrandPalette.accentHex(dark: true), surface))
        }
        // The other way round would not: this is why it is a pair.
        #expect(BrandPalette.contrast(BrandPalette.teal, 0xFFFFFF) < 3)
        #expect(BrandPalette.contrast(BrandPalette.deep, 0x1E1E1E) < 3)
    }

    @Test func theAccentIsTheBrandPairAndFollowsTheAppearance() {
        #expect(BrandPalette.accentHex(dark: false) == 0x16506F)
        #expect(BrandPalette.accentHex(dark: true) == 0x3CBFBC)
        func resolved(_ name: NSAppearance.Name) -> NSColor {
            var color = NSColor.clear
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                color = BrandPalette.accent.usingColorSpace(.sRGB)!
            }
            return color
        }
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        #expect(resolved(.aqua).isClose(to: BrandPalette.color(BrandPalette.deep)))
        #expect(resolved(.darkAqua).isClose(
            to: BrandPalette.color(BrandPalette.accentHex(dark: true, highContrast: highContrast))))
    }

    /// The indicator, drawn: while listening its microphone and meter are the
    /// accent and nothing in it is red; a problem is orange.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theListeningIndicatorIsDrawnInTheAccent(appearance: NSAppearance.Name) throws {
        let view = VoiceIndicatorView()
        view.appearance = NSAppearance(named: appearance)
        view.state = .listening
        view.level = 1
        let listening = try Snapshot.bitmap(of: view, size: view.fittingSize)
        let accent = BrandPalette.color(BrandPalette.accentHex(
            dark: appearance == .darkAqua, highContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast))
        #expect(Snapshot.count(in: listening, near: accent) > 60, "microphone and meter")
        #expect(Snapshot.count(in: listening, near: NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)) == 0)
        Snapshot.save(listening, "indicator-listening-\(appearance == .darkAqua ? "dark" : "light")")

        view.state = .notice(.microphoneDenied)
        let problem = try Snapshot.bitmap(of: view, size: view.fittingSize)
        #expect(Snapshot.count(in: problem, near: accent) == 0, "a problem never looks like listening")
        Snapshot.save(problem, "indicator-problem-\(appearance == .darkAqua ? "dark" : "light")")
    }

    /// The views draw, at the sizes they are shown at. With OBADH_SNAPSHOT_DIR set
    /// (as TEST_RUNNER_OBADH_SNAPSHOT_DIR for xcodebuild) the pictures are kept.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theTutorialAndTheCardDraw(appearance: NSAppearance.Name) throws {
        let status = VoiceShortcutStatus.evaluate(
            toggle: VoiceSettings.defaultToggleShortcut, hold: VoiceSettings.defaultHoldShortcut, system: .none)
        let suffix = appearance == .darkAqua ? "dark" : "light"
        for (name, time) in [("hold", 3.0), ("tap", VoiceTutorialScript.sceneLength + 2.5)] {
            let tutorial = NSHostingView(rootView: VoiceTutorialView(status: status, pinnedAt: time)
                .padding(24).frame(width: 420).background(Color(nsColor: .windowBackgroundColor)))
            tutorial.appearance = NSAppearance(named: appearance)
            let bitmap = try Snapshot.bitmap(of: tutorial, size: tutorial.fittingSize)
            #expect(bitmap.pixelsWide > 400 && bitmap.pixelsHigh > 150)
            Snapshot.save(bitmap, "tutorial-\(name)-\(suffix)")
        }
        let card = NSHostingView(rootView: WhatsNewCardView(
            version: "1.2", usage: VoiceTutorialCopy.usage(status)!, onShow: {}, onSettings: {}, onClose: {}))
        card.appearance = NSAppearance(named: appearance)
        let bitmap = try Snapshot.bitmap(of: card, size: card.fittingSize)
        #expect(bitmap.pixelsWide >= 340)
        Snapshot.save(bitmap, "whats-new-card-\(suffix)")
    }
}

/// Draws a view into a bitmap without a screen.
@MainActor
enum Snapshot {
    struct Failed: Error {}

    static func bitmap(of view: NSView, size: CGSize) throws -> NSBitmapImageRep {
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failed() }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    static func count(in bitmap: NSBitmapImageRep, near color: NSColor) -> Int {
        var count = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                if let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   pixel.alphaComponent > 0.9, pixel.isClose(to: color) { count += 1 }
            }
        }
        return count
    }

    static func save(_ bitmap: NSBitmapImageRep, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["OBADH_SNAPSHOT_DIR"],
              let data = bitmap.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}

extension NSColor {
    /// Within a few steps per channel, in sRGB.
    func isClose(to other: NSColor, tolerance: CGFloat = 0.04) -> Bool {
        guard let a = usingColorSpace(.sRGB), let b = other.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < tolerance
            && abs(a.greenComponent - b.greenComponent) < tolerance
            && abs(a.blueComponent - b.blueComponent) < tolerance
    }
}
