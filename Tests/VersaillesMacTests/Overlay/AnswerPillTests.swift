import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

@Suite("Answer layout")
struct AnswerLayoutTests {
    static let long = "Fotossíntese é o processo em que as plantas usam luz, água e gás carbônico para produzir o próprio alimento."

    @Test func aWordNeverChangesLineWhileTheRestIsWritten() {
        let words = Self.long.split(separator: " ").map(String.init)
        var before: [String] = []
        for count in 1...words.count {
            let lines = AnswerLayout(words[..<count].joined(separator: " "), isComplete: false).lines
            for (old, new) in zip(before, lines) { #expect(new.hasPrefix(old)) }
            #expect(lines.count >= before.count)
            before = lines
        }
    }

    @Test func nothingIsLostAndEveryLineFits() {
        for text in [Self.long, "Sim.", String(repeating: "a", count: 300), Self.long + " " + Self.long + " " + Self.long] {
            let layout = AnswerLayout(text, isComplete: true)
            #expect(layout.lines.joined().filter { $0 != " " } == text.filter { $0 != " " })
            #expect(layout.widestLine <= AnswerLayout.maximumTextWidth + 1)
        }
    }

    @Test func itGrowsToFiveLinesAndThenScrolls() {
        let short = AnswerLayout("Camberra.", isComplete: true)
        #expect(short.size.height == 56 && !short.scrolls)
        let endless = AnswerLayout(String(repeating: Self.long + " ", count: 4), isComplete: true)
        #expect(endless.scrolls && endless.size.height == 56 + 4 * AnswerLayout.lineHeight)
    }
}

@Suite("Answer motion")
struct AnswerMotionTests {
    @Test func aNewTargetHalfwayKeepsPlaceAndSpeed() {
        var spring = DobraSpring(190)
        spring.move(to: 330, at: 10)
        let step = 0.0005, t = 10.12
        let (place, speed) = (spring.value(at: t), (spring.value(at: t) - spring.value(at: t - step)) / step)
        spring.move(to: 480, at: t)
        #expect(abs(spring.value(at: t) - place) < 0.01)
        #expect(abs((spring.value(at: t + step) - spring.value(at: t)) / step - speed) < abs(speed) * 0.1 + 5)
        #expect(spring.value(at: t + DobraSpring.duration) == 480)
    }

    /// From "Pensando" to five lines, as the text arrives: no jump between two frames of a 120 Hz screen.
    @MainActor @Test func thePillNeverJumpsWhileTheAnswerIsWritten() {
        let answer = AnswerPresentation(from: .thinking, size: CGSize(width: 190, height: 56), fadesIn: false, reduced: false, at: 0)
        let words = String(repeating: AnswerLayoutTests.long + " ", count: 3).split(separator: " ").map(String.init)
        var previous = answer.frame(at: 0), written = 0
        #expect(previous.width == 190 && previous.height == 56 && previous.opacity == 1)
        for index in 1...240 {
            let now = Double(index) / 120
            if index % 8 == 1, written < words.count {
                written = min(words.count, written + 4)
                answer.write(words[..<written].joined(separator: " "), isComplete: written == words.count, at: now)
            }
            let frame = answer.frame(at: now)
            #expect(abs(frame.width - previous.width) < 32 && abs(frame.height - previous.height) < 8, "frame \(index)")
            #expect(frame.opacity == 1)
            previous = frame
        }
        #expect(previous.height == answer.targetSize.height)
    }

    @MainActor @Test func reducedMotionOnlyFades() {
        let answer = AnswerPresentation(from: .thinking, size: CGSize(width: 190, height: 56), fadesIn: false, reduced: true, at: 0)
        answer.write(AnswerLayoutTests.long, isComplete: true, at: 0)
        for now in [0.0, 0.05, 0.1, 0.5] {
            #expect(answer.frame(at: now).width == answer.targetSize.width && answer.frame(at: now).height == answer.targetSize.height)
            #expect(answer.pieces(at: now).allSatisfy { $0.opacity == 1 })
        }
        #expect(answer.frame(at: 0).opacity == 0 && answer.frame(at: 0.5).opacity == 1)
    }
}

@Suite("Answer reading time")
struct AnswerReadingTimeTests {
    @Test func threeSecondsAndSixtyMillisecondsALetterUpToTwelve() {
        #expect(AnswerReadingTime.total(characters: 0) == .seconds(3))
        #expect(AnswerReadingTime.total(characters: 50) == .seconds(6))
        #expect(AnswerReadingTime.total(characters: 600) == .seconds(12))
    }

    @Test func thePointerStopsTheTime() {
        let start = ContinuousClock.now
        var time = AnswerReadingTime(characters: 50, now: start)
        time.pause(now: start + .seconds(2))
        #expect(time.remaining(now: start + .seconds(60)) == nil)
        time.resume(now: start + .seconds(60))
        #expect(time.remaining(now: start + .seconds(61)) == .seconds(3))
        time.pause(now: start + .milliseconds(63_900))
        time.resume(now: start + .seconds(70))
        #expect(time.remaining(now: start + .seconds(70)) == AnswerReadingTime.afterPointer)
    }
}

@Suite("Live words")
struct LiveWordsTests {
    @Test func wordsKeepTheirPlaceAndTheLineOnlyMovesLeft() {
        var line = LiveWordsLayout()
        let words = "Me explica em poucas palavras por que o céu fica laranja no fim da tarde".split(separator: " ")
        var shift: CGFloat = 0
        var places: [Int: CGFloat] = [:]
        for count in 1...words.count {
            line.hear(words[..<count].joined(separator: " "), width: 280)
            #expect(line.shift >= shift)
            shift = line.shift
            for word in line.words {
                if let known = places[word.id] { #expect(word.x == known) }
                places[word.id] = word.x
            }
        }
        #expect(shift > 0)
        let corrected = line.words[2].x
        line.hear("Me explica em poucas palavras por que o seu fica laranja no fim da tarde", width: 280)
        #expect(line.words[2].x == corrected && line.shift == shift, "what comes before a correction stays still")
    }

    @Test func anotherSentenceStartsAtTheLeft() {
        var line = LiveWordsLayout()
        line.hear("Me explica em poucas palavras por que o céu fica laranja no fim da tarde", width: 280)
        line.hear("Abre", width: 280)
        #expect(line.shift == 0 && line.words.map(\.text) == ["Abre"])
    }

    @MainActor @Test func thePillSaysGoAheadThenTheWordsThenWhatWasDone() {
        let model = InvocationPanelModel()
        model.listening = .held
        model.update(phase: .listening, mode: .voiceOnly, announcement: appText("Pronto. Fale.", "Ready. Speak.", chinese: "已就绪，请说话。"), audioLevel: 0)
        #expect(model.showsLiveWords && model.liveNote == MentionPanelStrings.speakNow())
        model.hear("abre as notas")
        #expect(model.liveNote == nil && model.heard == "abre as notas")
        model.update(phase: .listening, mode: .voiceOnly, announcement: "Abri Notas", audioLevel: 0)
        #expect(model.liveNote == "Abri Notas")
        model.hear("abre as notas e")
        #expect(model.liveNote == "Abri Notas", "readable for a moment under someone who goes on talking")
        model.hear("abre as notas e cria", now: .now + .seconds(1))
        #expect(model.liveNote == nil)
        model.listening = nil
        #expect(!model.showsLiveWords, "typing is as it was")
    }
}

/// These put a moving panel on the screen: with the rest of the suite they would hold the main thread others wait for.
private let aScreen = ConditionTrait.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly)

/// The overlay itself, without looking at the screen: what is shown, for how long, and what takes it away.
@Suite("Answer in the overlay", .serialized) @MainActor
struct AnswerOverlayTests {
    private func overlay(copy: @escaping @MainActor (String) -> Void = { _ in }) -> NotchOverlay {
        _ = NSApplication.shared
        return NotchOverlay(copy: copy, reduceMotion: { false })
    }

    @Test(aScreen) func itOutlivesItsSessionAndLeavesWithEscape() async {
        let overlay = overlay()
        await overlay.show(state: .thinking, detail: nil)
        await overlay.showAnswer("A capital", isComplete: false)
        #expect(overlay.answer?.isComplete == false)
        await overlay.showAnswer("A capital é Camberra.", isComplete: true)
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()
        #expect(overlay.isShowingAnswer)
        overlay.escapeAnswer()
        #expect(!overlay.isShowingAnswer)
    }

    @Test(aScreen) func aStopHalfwayAndANewRequestTakeItAway() async {
        let overlay = overlay()
        await overlay.showAnswer("A capital", isComplete: false)
        await overlay.hide()
        #expect(!overlay.isShowingAnswer)
        await overlay.showAnswer("Camberra.", isComplete: true)
        await overlay.show(state: .listening, detail: nil)
        #expect(!overlay.isShowingAnswer)
        overlay.yieldToTypingField()
    }

    @Test(aScreen) func aClickCopiesTheWholeAnswerAndSaysSo() async {
        var copied: [String] = []
        let overlay = overlay { copied.append($0) }
        await overlay.showAnswer("Camberra", isComplete: false)
        overlay.copyAnswer()
        #expect(copied.isEmpty, "not half an answer")
        await overlay.showAnswer("Camberra.", isComplete: true)
        overlay.pointer(over: true)
        #expect(overlay.answer?.mark == .copy)
        overlay.copyAnswer()
        #expect(copied == ["Camberra."] && overlay.answer?.mark == .copied)
        overlay.escapeAnswer()
    }

    /// Text on glass, on a light and on a dark screen: 4.5 to 1 at least (WCAG AA).
    @Test(arguments: PillTheme.allCases, [true, false])
    func theTextIsReadable(theme: PillTheme, dark: Bool) throws {
        let answer = AnswerPresentation(from: .thinking, size: CGSize(width: 190, height: 56), fadesIn: false, reduced: false, at: 0)
        answer.write(AnswerLayoutTests.long, isComplete: true, at: 0)
        let size = CGSize(width: 560, height: 240)
        let view = ZStack { dark ? Color.black : Color.white; AnswerPill(answer: answer, instant: 2) }
            .environment(\.pillThemeOverride, theme).environment(\.pillReduceTransparencyOverride, true)
            .environment(\.colorScheme, dark ? .dark : .light).frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let bytes = try #require(image.bitmapData), samples = image.samplesPerPixel
        let scale = CGFloat(image.pixelsWide) / size.width
        func linear(_ byte: UInt8) -> CGFloat {
            let c = CGFloat(byte) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        // The text block: every pixel is glass, ink, or the edge between them.
        let left = (size.width - answer.targetSize.width) / 2 + AnswerLayout.leading
        var light: [CGFloat] = []
        for y in stride(from: 54.0, to: 54 + answer.layout.visibleHeight, by: 1) {
            for x in stride(from: left, to: left + answer.layout.widestLine, by: 1) {
                let pixel = bytes + Int(y * scale) * image.bytesPerRow + Int(x * scale) * samples
                light.append(0.2126 * linear(pixel[0]) + 0.7152 * linear(pixel[1]) + 0.0722 * linear(pixel[2]))
            }
        }
        light.sort()
        // The glass is most of it; its least favourable shade against the ink.
        let ink = light[light.count / 2] > 0.4 ? light[light.count / 200] : light[light.count - 1 - light.count / 200]
        let glass = light[light.count / 2] > 0.4 ? light[light.count * 4 / 10] : light[light.count * 6 / 10]
        let ratio = (max(ink, glass) + 0.05) / (min(ink, glass) + 0.05)
        #expect(ratio >= 4.5, "\(theme.rawValue) dark=\(dark): \(ratio)")
    }
}
