import SwiftUI

/// A short loop that shows voice typing being used: the shortcut's keys going
/// down, the indicator appearing by the caret, and words arriving, the last one
/// underlined until it settles. One scene for holding the shortcut, one for
/// tapping it, with the keys as they are set on this Mac.
///
/// Drawn in code from `VoiceTutorialScript`; there is no video and no image. With
/// Reduce Motion on it is a single still frame, and the caption below it lists
/// what the scenes would have shown.
///
/// The installer shows it on its voice screen, and the input method shows it after
/// an update that adds voice typing and from Settings.
struct VoiceTutorialView: View {
    let script: VoiceTutorialScript

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var startedAt = Date()

    /// A fixed moment to show instead of playing, for previews and for pictures
    /// of the view taken in tests.
    private let pinnedTime: TimeInterval?

    init(status: VoiceShortcutStatus, pinnedAt time: TimeInterval? = nil) {
        script = VoiceTutorialScript(status: status)
        pinnedTime = time
    }

    var body: some View {
        Group {
            if let pinnedTime {
                let frame = script.frame(at: pinnedTime)
                content(frame, captions: frame.map { [$0.scene.caption] } ?? [])
            } else if reduceMotion {
                content(script.stillFrame, captions: script.scenes.map(\.caption))
            } else {
                TimelineView(.animation) { timeline in
                    let frame = script.frame(at: timeline.date.timeIntervalSince(startedAt))
                    content(frame, captions: frame.map { [$0.scene.caption] } ?? [])
                }
            }
        }
        .onAppear { startedAt = Date() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        script.scenes.isEmpty
            ? "Voice typing has no shortcut set."
            : script.scenes.map(\.caption).joined(separator: ". ") + "."
    }

    @ViewBuilder
    private func content(_ frame: VoiceTutorialScript.Frame?, captions: [String]) -> some View {
        VStack(spacing: 10) {
            stage(frame)
            if let frame {
                HStack(spacing: 5) {
                    ForEach(Array(frame.scene.keycaps.enumerated()), id: \.offset) { _, cap in
                        TutorialKeycap(label: cap, isDown: frame.keysDown)
                    }
                }
                .opacity(frame.opacity)
                VStack(spacing: 2) {
                    ForEach(captions, id: \.self) { caption in
                        Text(caption)
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .opacity(reduceMotion ? 1 : frame.opacity)
            } else {
                Text("No shortcut is set. Start Voice Typing from Obadh's menu in the menu bar.")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    /// A text field in miniature: a line of text with a caret, and the indicator
    /// under the caret where the real one sits.
    private func stage(_ frame: VoiceTutorialScript.Frame?) -> some View {
        let line = frame.map(line(for:)) ?? Text("")
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(scheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.75))
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.obadhTeal.opacity(0.28), lineWidth: 1)

            HStack(spacing: 1.5) {
                line
                    .font(.system(size: 17))
                    .lineLimit(1)
                    .fixedSize()
                // The caret.
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.obadhAccent)
                    .frame(width: 2, height: 20)
            }
            .frame(height: 24)
            .overlay(alignment: .bottomTrailing) {
                TutorialIndicator(level: frame?.level ?? 0)
                    .fixedSize()
                    .opacity(frame?.indicatorVisible == true ? 1 : 0)
                    .scaleEffect(frame?.indicatorVisible == true ? 1 : 0.92, anchor: .topLeading)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: frame?.indicatorVisible)
                    // Its leading edge under the caret, its top just below the line.
                    .alignmentGuide(.trailing) { $0[.leading] + 6 }
                    .alignmentGuide(.bottom) { $0[.top] - 7 }
            }
            .padding(.leading, 18)
            .padding(.top, 16)
            .opacity(frame?.opacity ?? 1)
        }
        .frame(height: 92)
        .frame(maxWidth: .infinity)
    }

    private func line(for frame: VoiceTutorialScript.Frame) -> Text {
        var text = AttributedString(frame.committed.joined(separator: " "))
        if let tentative = frame.tentative {
            if !frame.committed.isEmpty { text += AttributedString(" ") }
            var forming = AttributedString(tentative)
            forming.underlineStyle = .single
            forming.foregroundColor = .primary.opacity(0.75)
            text += forming
        }
        return Text(text)
    }
}

/// One key of the shortcut. Down, it sinks a little and takes the accent.
private struct TutorialKeycap: View {
    let label: String
    let isDown: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(label)
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(isDown ? Color.white : Color.primary)
            .padding(.horizontal, 9)
            .frame(minWidth: 32, minHeight: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isDown
                          ? AnyShapeStyle(Color.obadhDeep)
                          : AnyShapeStyle(Color.primary.opacity(scheme == .dark ? 0.14 : 0.07)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isDown ? Color.obadhTeal.opacity(0.9) : Color.primary.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(isDown ? 0 : 0.14), radius: 1, y: 1.5)
            .offset(y: isDown ? 1.5 : 0)
            .scaleEffect(isDown ? 0.97 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.12), value: isDown)
    }
}

/// The caret indicator, as `VoiceIndicatorView` draws it while listening: a
/// microphone and five bars in the accent, then "Listening".
private struct TutorialIndicator: View {
    let level: Double

    @Environment(\.colorScheme) private var scheme
    private static let shape: [Double] = [0.45, 0.75, 1, 0.75, 0.45]

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "mic.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.obadhAccent)
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule()
                        .fill(Color.obadhAccent)
                        .frame(width: 3, height: max(3, 3 + 12 * level * Self.shape[index]))
                }
            }
            .frame(height: 16)
            Text("Listening")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(
            Capsule().fill(scheme == .dark ? Color(white: 0.20) : Color(white: 0.97))
        )
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
    }
}

#Preview("Hold") {
    VoiceTutorialView(status: .evaluate(toggle: VoiceSettings.defaultToggleShortcut,
                                        hold: VoiceSettings.defaultHoldShortcut, system: .none), pinnedAt: 3)
        .padding(24)
        .frame(width: 420)
}

#Preview("Playing") {
    VoiceTutorialView(status: .evaluate(toggle: VoiceSettings.defaultToggleShortcut,
                                        hold: VoiceSettings.defaultHoldShortcut, system: .none))
        .padding(24)
        .frame(width: 420)
}
