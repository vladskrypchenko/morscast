import AppKit
import SwiftUI

@main
@MainActor
struct DictationFieldTest {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await testDelivery()
        try await testScopedCancellation()
        try await testChatSwitch()
        try await testWindowClose()
        try await testQueuedCancellation(closing: false)
        try await testQueuedCancellation(closing: true)
        try await testLiveDeliveryFailure()
        try await testQueuedLiveChunk(cancelling: false)
        try await testQueuedLiveChunk(cancelling: true)
        try await testSoundsOff()
        try await testSounds()
        try await testCancelSilently()
        try await testCancelDuringStartCue()
        try await testBluetoothStartCue()
        try await testTranslationIssue()
        try await testTinyASRStream(pastesLive: true)
        try await testTinyASRStream(pastesLive: false)
        print("ALL PASSED")
    }

    private static func testDelivery() async throws {
        for mode in [DictationMode.toggle, .pushToTalk] {
            let fixture = Fixture()
            fixture.settings.dictationMode = mode
            let editor = ComposerTextView()
            try await fixture.start(into: editor)
            fixture.coordinator.toggle(into: editor)
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("Spoken words")
            try await wait { fixture.coordinator.field == nil }
            expect(editor.string == "Spoken words", "Both shortcut modes insert the field's transcript")
            expect(Paster.copies.isEmpty, "A field mic ignores the copy-only destination setting")
        }
    }

    private static func testScopedCancellation() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        fixture.coordinator.toggle(into: editor)
        fixture.coordinator.cancel(in: editor)
        try await wait { fixture.capture.stopCount > 0 }
        expect(fixture.coordinator.field == nil, "Cancellation covers a recording still starting")
        expect(!fixture.capture.isRecording, "A canceled start cannot leave recording active")

        try await fixture.start(into: editor)
        fixture.coordinator.cancel(in: ComposerTextView())
        expect(fixture.capture.isRecording, "Another editor cannot cancel this session")
        expect(fixture.coordinator.field != nil, "Unrelated teardown preserves the field owner")
        fixture.coordinator.cancel(in: editor)
        try await wait { !fixture.capture.isRecording }
    }

    private static func testChatSwitch() async throws {
        let fixture = Fixture()
        let state = SurfaceState()
        let first = state.chat
        let second = Draft("Second draft")
        let surface = Surface(state: state, dictation: fixture.coordinator)
        defer { surface.close() }
        try await wait { surface.editor != nil }
        let editor = surface.editor!
        try await fixture.start(into: editor)
        fixture.coordinator.accept()
        try await wait { fixture.models.pending != nil }
        state.chat = second
        try await wait { surface.editor?.string == second.text }
        expect(surface.editor === editor, "Chat switching exercises the same reused editor")
        expect(fixture.coordinator.field == nil, "Rebinding cancels the old chat's transcription")
        fixture.models.finish("Late speech for the first chat")
        try await wait { fixture.models.finished }
        await fixture.queue.drain()
        expect(first.text == "First draft", "Canceled transcription leaves the original draft intact")
        expect(second.text == "Second draft", "Canceled transcription cannot enter the new chat")
        expect(fixture.messages.isEmpty, "Destination cancellation does not report an insertion error")
    }

    private static func testWindowClose() async throws {
        let fixture = Fixture()
        let state = SurfaceState()
        let surface = Surface(state: state, dictation: fixture.coordinator)
        try await wait { surface.editor != nil }
        let oldEditor = surface.editor!
        try await fixture.start(into: oldEditor)
        surface.close()
        try await wait { fixture.coordinator.field == nil && !fixture.capture.isRecording }
        expect(!oldEditor.isEditable, "Teardown rejects delayed in-process writes")
        expect(oldEditor.delegate == nil, "Teardown releases the old draft binding")
        expect(oldEditor.onDropFiles == nil, "Teardown releases attachment callbacks")

        let reopened = Surface(state: state, dictation: fixture.coordinator)
        defer { reopened.close() }
        try await wait { reopened.editor != nil }
        expect(reopened.editor !== oldEditor, "Reopening creates a fresh editor")
        try await fixture.start(into: reopened.editor!)
        expect(fixture.capture.isRecording, "The reopened field can start its own recording")
        fixture.coordinator.cancel(in: reopened.editor!)
        try await wait { !fixture.capture.isRecording }
    }

    private static func testQueuedCancellation(closing: Bool) async throws {
        let fixture = Fixture()
        let state = SurfaceState()
        let first = state.chat
        let surface = Surface(state: state, dictation: fixture.coordinator)
        defer { surface.close() }
        try await wait { surface.editor != nil }
        let editor = surface.editor!
        var release: CheckedContinuation<Void, Never>?
        fixture.queue.enqueue(isAutomatic: false) {
            await withCheckedContinuation { release = $0 }
        }
        try await wait { release != nil }
        try await fixture.start(into: editor)
        fixture.coordinator.accept()
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("Already transcribed")
        try await wait { !fixture.panel.isVisible }
        expect(fixture.coordinator.field?.isTranscribing == true, "Queued insertion retains its session")

        if closing {
            surface.close()
        } else {
            state.chat = Draft("New chat")
            try await wait { surface.editor?.string == "New chat" }
        }
        try await wait { fixture.coordinator.field == nil }
        release?.resume()
        await fixture.queue.drain()
        expect(first.text == "First draft", "Queued speech cannot write into its canceled draft")
        expect(state.chat.text == (closing ? "First draft" : "New chat"), "Queued speech cannot cross chats")
        expect(fixture.messages.isEmpty, "Discarding queued speech is silent")
    }

    private static func testLiveDeliveryFailure() async throws {
        let fixture = Fixture()
        fixture.settings.dictationDestination = .paste
        fixture.settings.dictationLiveInsertion = true
        _ = fixture.coordinator
        fixture.capture.snapshotSamples =
            [Float](repeating: 0.5, count: 32_000)
            + [Float](repeating: 0, count: 16_000)
        fixture.coordinator.pressed()
        try await waitLong { fixture.capture.isRecording }
        try await waitLong { fixture.models.pending != nil }
        fixture.models.finish("Spoken words")
        try await wait { fixture.models.finished }
        fixture.coordinator.accept()
        try await waitLong { !fixture.messages.isEmpty }
        expect(
            fixture.messages == ["Couldn't paste some dictation into this app"],
            "A failed live chunk is reported once at finish, never silently lost")
        expect(Paster.copies.isEmpty, "A paste destination copies nothing on the way out")
    }

    private static func testQueuedLiveChunk(cancelling: Bool) async throws {
        let fixture = Fixture()
        fixture.settings.dictationLiveInsertion = true
        let editor = ComposerTextView()
        var release: CheckedContinuation<Void, Never>?
        fixture.queue.enqueue(isAutomatic: false) {
            await withCheckedContinuation { release = $0 }
        }
        try await wait { release != nil }
        try await fixture.start(into: editor)
        fixture.capture.snapshotSamples =
            [Float](repeating: 0.5, count: 32_000)
            + [Float](repeating: 0, count: 16_000)
        try await waitLong { fixture.models.pending != nil }
        fixture.models.finish("Spoken words")
        try await wait { fixture.models.finished }

        guard cancelling else {
            fixture.coordinator.toggle(into: editor)
            release?.resume()
            try await wait { fixture.coordinator.field == nil }
            expect(editor.string == "Spoken words", "Finishing lets a queued live chunk land")
            expect(fixture.messages.isEmpty, "A landed live chunk reports nothing")
            return
        }
        fixture.coordinator.cancel(in: editor)
        release?.resume()
        await fixture.queue.drain()
        try await wait { !fixture.capture.isRecording }
        fixture.settings.dictationLiveInsertion = false
        // Stopping ignores a toggle, so retry until the cancelled session has wound down.
        try await wait {
            if fixture.coordinator.field == nil { fixture.coordinator.toggle(into: editor) }
            return fixture.capture.isRecording
        }
        fixture.coordinator.toggle(into: editor)
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("More words")
        try await wait { fixture.coordinator.field == nil }
        expect(editor.string == "More words", "Cancelling drops a queued live chunk")
        expect(fixture.messages.isEmpty, "A chunk dropped by cancelling never fails the next session")
    }

    private static func testSoundsOff() async throws {
        let fixture = Fixture()
        fixture.settings.dictationPlaysSounds = false
        let editor = ComposerTextView()
        AudioEvents.log = []
        fixture.coordinator.toggle(into: editor)
        expect(AudioEvents.log == ["duck"], "Without sounds, ducking still starts at the press")
        try await wait { fixture.capture.isRecording }
        fixture.coordinator.toggle(into: editor)
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("Spoken words")
        try await wait { fixture.coordinator.field == nil }
        expect(
            !AudioEvents.log.contains("start cue") && !AudioEvents.log.contains("stop cue"),
            "No cue plays unless sounds are on")
    }

    private static func testSounds() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        AudioEvents.log = []
        try await fixture.start(into: editor)
        try await Task.sleep(for: .milliseconds(20))
        expect(AudioEvents.log.isEmpty, "The start cue waits for the microphone's first samples")
        fixture.capture.onLevels?([])
        try await wait { AudioEvents.log.contains("duck") }
        expect(
            AudioEvents.log == ["start cue", "duck"],
            "The start cue plays on the first samples, with ducking")
        fixture.coordinator.toggle(into: editor)
        expect(
            AudioEvents.log == ["start cue", "duck", "restore", "stop cue"],
            "The stop cue plays once the volume is restored, before the microphone closes")
        expect(fixture.capture.isRecording, "The microphone is still open when the stop cue plays")
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("Spoken words")
        try await wait { fixture.coordinator.field == nil }
        expect(editor.string == "Spoken words", "Sounds leave the transcript untouched")
    }

    private static func testCancelSilently() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        AudioEvents.log = []
        try await fixture.start(into: editor)
        fixture.capture.onLevels?([])
        try await wait { AudioEvents.log.contains("duck") }
        fixture.coordinator.cancel(in: editor)
        try await wait { !fixture.capture.isRecording }
        try await Task.sleep(for: .milliseconds(50))
        expect(!AudioEvents.log.contains("stop cue"), "Cancelling plays no stop cue")
    }

    private static func testCancelDuringStartCue() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        AudioEvents.log = []
        try await fixture.start(into: editor)
        fixture.capture.isBluetooth = true
        fixture.capture.onLevels?([])
        fixture.coordinator.cancel(in: editor)
        try await Task.sleep(for: .milliseconds(600))
        expect(
            !AudioEvents.log.contains("start cue") && !AudioEvents.log.contains("duck"),
            "A session cancelled before its start cue plays no cue and never ducks")
    }

    private static func testBluetoothStartCue() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        AudioEvents.log = []
        try await fixture.start(into: editor)
        fixture.capture.isBluetooth = true
        let samples = ContinuousClock.now
        fixture.capture.onLevels?([])
        try await wait { AudioEvents.log.contains("start cue") }
        expect(
            ContinuousClock.now - samples >= .milliseconds(500),
            "A Bluetooth microphone delays the start cue until its headset has switched output")
        fixture.coordinator.cancel(in: editor)
    }

    /// The live poll sleeps longer than `wait` allows.
    private static func waitLong(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CocoaError(.coderInvalidValue) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private static func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CocoaError(.coderInvalidValue) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private static func testTranslationIssue() async throws {
        let fixture = Fixture()
        fixture.translator = StubTranslator(issue: "Add a Claude connection")
        fixture.coordinator.pressedTranslate()
        try await Task.sleep(for: .milliseconds(50))
        expect(fixture.messages == ["Add a Claude connection"], "A translator that can't run says why")
        expect(DictationCapture.latest?.isRecording != true, "and nothing is recorded in vain")

        let switchedOff = Fixture()
        switchedOff.translator = StubTranslator(issue: nil)
        switchedOff.settings.dictationTranslationEnabled = false
        switchedOff.coordinator.pressedTranslate()
        try await Task.sleep(for: .milliseconds(50))
        expect(DictationCapture.latest?.isRecording != true, "Its own switch off means no recording")

        let untranslated = Fixture()
        untranslated.coordinator.pressedTranslate()
        try await Task.sleep(for: .milliseconds(50))
        expect(untranslated.messages.isEmpty, "Without a translator the shortcut does nothing")
    }

    private static func testTinyASRStream(pastesLive: Bool) async throws {
        let fixture = Fixture()
        fixture.settings.dictationModel = .tinyEnRuUk
        fixture.settings.dictationStreamingLanguage = "ru"
        fixture.settings.dictationLiveInsertion = pastesLive
        fixture.models.streamUpdates = [DictationStreamUpdate(committed: "Привет.", tentative: "Пока")]
        fixture.models.streamRest = "Пока."
        let editor = ComposerTextView()
        try await fixture.start(into: editor)
        fixture.capture.snapshotSamples = [Float](repeating: 0, count: 3_200)
        try await wait { !fixture.panel.state.preview.isEmpty }
        expect(fixture.models.streamLanguage == "ru", "The live session gets the pack's chosen language")
        expect(fixture.panel.state.preview == "Привет.| Пока", "The panel previews final words and the guess")
        let pushes = fixture.models.pushes
        fixture.capture.snapshotSamples = [Float](repeating: 0, count: 6_400)
        try await wait { fixture.models.pushes > pushes }
        try await Task.sleep(for: .milliseconds(50))
        expect(fixture.panel.state.clears == 0, "A step with no new guess leaves the preview alone")
        if pastesLive {
            try await wait { editor.string == "Привет." }
        } else {
            try await Task.sleep(for: .milliseconds(300))
            expect(editor.string.isEmpty, "Without live insertion, streamed words wait for the end")
        }
        fixture.coordinator.toggle(into: editor)
        try await wait { fixture.coordinator.field == nil }
        expect(editor.string == "Привет. Пока.", "Finishing pastes what the stream had not yet delivered")
        expect(fixture.models.openStreams == 0, "The live session is finished, not left holding the helper")
        expect(fixture.messages.isEmpty, "A finished live session reports nothing")
    }

    @MainActor
    private final class StubTranslator: DictationTranslating {
        let problem: String?
        init(issue: String?) { problem = issue }
        func issue() -> String? { problem }
        func translate(
            _ request: DictationTranslationRequest, onText: @escaping @MainActor (String) -> Void
        ) async throws -> String { request.transcript }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
        print("PASS  \(message)")
    }

    @MainActor
    private final class Fixture {
        let settings = AppSettings()
        let models = DictationModelStore()
        let queue = DeliveryQueue()
        var messages: [String] = []
        var translator: (any DictationTranslating)?
        lazy var coordinator = DictationCoordinator(
            settings: settings, hotKeys: HotKeyManager(), models: models,
            injector: TextInjector(
                clipboardManager: ClipboardManager(), settings: settings, deliveryQueue: queue),
            audioDucker: DictationAudioDucker(), translator: translator, confirmEnable: { false },
            showMessage: { [weak self] message, _ in self?.messages.append(message) })

        var capture: DictationCapture { DictationCapture.latest! }
        var panel: DictationPanelController { DictationPanelController.latest! }

        func start(into editor: ComposerTextView) async throws {
            coordinator.toggle(into: editor)
            try await wait { capture.isRecording }
            expect(coordinator.field?.editor == ObjectIdentifier(editor), "The session belongs to its editor")
        }
    }

    @MainActor
    @Observable
    fileprivate final class Draft {
        let id = UUID()
        var text: String
        init(_ text: String) { self.text = text }
    }

    @MainActor
    @Observable
    fileprivate final class SurfaceState {
        var chat = Draft("First draft")
    }

    private struct Root: View {
        let state: SurfaceState
        let dictation: DictationCoordinator

        var body: some View { Composer(chat: state.chat, dictation: dictation) }
    }

    private struct Composer: View {
        let chat: Draft
        let dictation: DictationCoordinator
        @State private var handle = ComposerTextViewHandle()
        @State private var targeted = false

        var body: some View {
            @Bindable var chat = chat
            ChatComposerTextView(
                text: $chat.text, focusKey: chat.id, maximumTextHeight: 180, handle: handle,
                isFileDragTargeted: $targeted, onDropFiles: { _ in },
                onInvalidate: { dictation.cancel(in: $0) }, onSubmit: {})
        }
    }

    @MainActor
    private final class Surface {
        private var window: NSWindow?

        init(state: SurfaceState, dictation: DictationCoordinator) {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 500, height: 200),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Root(state: state, dictation: dictation))
            window.contentView?.layoutSubtreeIfNeeded()
            self.window = window
        }

        var editor: ComposerTextView? { window?.contentView.flatMap(Self.findEditor) }

        func close() {
            window?.close()
            window = nil
        }

        private static func findEditor(_ view: NSView) -> ComposerTextView? {
            if let editor = view as? ComposerTextView { return editor }
            return view.subviews.lazy.compactMap(findEditor).first
        }
    }
}

@MainActor
final class AppSettings {
    var snippetsEnabled = false
    var dictationEnabled = true
    var dictationMode = DictationMode.toggle
    var dictationModel = DictationModel.redux
    var dictationMicrophone: String?
    var dictationLanguage: String?
    var dictationStreamingLanguage: String?
    var dictationDestination = DictationDestination.copy
    var dictationAdaptsCapitalization = true
    var dictationLiveInsertion = false
    var dictationPlaysSounds = true
    var dictationTranslationEnabled = true
    var dictationTranslationSpokenLanguage: String? = "Russian"
}

enum HotKeyAction { case dictation, dictationTranslate }

@MainActor
final class HotKeyManager {
    struct Binding {
        var shortcut: Int?
        var holdKey: Int?
    }
    func binding(for action: HotKeyAction) -> Binding? { nil }
    func conflictOwner(of binding: Binding, excluding action: HotKeyAction) -> String? { nil }
}

@MainActor
final class DictationCapture {
    static weak var latest: DictationCapture?
    var onLevels: (([Float]) -> Void)?
    var onLimit: (() -> Void)?
    var isRecording = false
    var isBluetooth = false
    var stopCount = 0

    init() { Self.latest = self }
    func start(microphoneID: String?) async throws { isRecording = true }
    var snapshotSamples: [Float] = []
    func snapshot() -> [Float] { snapshotSamples }
    func stop() async -> [Float] {
        isRecording = false
        stopCount += 1
        return [Float](repeating: 0, count: 1_600)
    }
}

@MainActor
final class DictationModelStore {
    var pending: CheckedContinuation<String, any Error>?
    var finished = false

    func isInstalled(_ model: DictationModel) -> Bool { true }
    func isReady(_ model: DictationModel) -> Bool { true }
    func download(_ model: DictationModel) async throws {}
    func delete(_ model: DictationModel) async throws {}
    func stop() async {}
    func prepareForTermination() {}

    func transcribe(_ samples: [Float], model: DictationModel, language: String?) async throws -> String {
        defer { finished = true }
        return try await withCheckedThrowingContinuation { pending = $0 }
    }

    var streamUpdates: [DictationStreamUpdate] = []
    var streamRest = ""
    var streamLanguage: String?
    var openStreams = 0

    func beginStream(model: DictationModel, language: String?) async throws -> UUID {
        openStreams += 1
        streamLanguage = language
        return UUID()
    }

    var pushes = 0

    func pushStream(_ id: UUID, samples: [Float]) async throws -> DictationStreamUpdate {
        pushes += 1
        return streamUpdates.isEmpty ? DictationStreamUpdate() : streamUpdates.removeFirst()
    }

    func finishStream(_ id: UUID) async throws -> String {
        openStreams -= 1
        return streamRest
    }

    func cancelStream(_ id: UUID) { openStreams -= 1 }

    func finish(_ text: String) {
        let continuation = pending
        pending = nil
        continuation?.resume(returning: text)
    }
}

@MainActor
final class DictationPanelController {
    enum Phase { case listening, transcribing }
    @MainActor
    final class State {
        var phase = Phase.listening
        var levels: [Float] = []
        var preview = ""
        var clears = 0
        func appendPreview(final: String, tentative: String) {
            guard !final.isEmpty || !tentative.isEmpty else { clears += 1; return }
            preview = final + "|" + tentative
        }
        func showTranslation(_ text: String) { translation = text }
        var translation = ""
    }
    static weak var latest: DictationPanelController?
    let state = State()
    var onAccept: (() -> Void)?
    var onCancel: (() -> Void)?
    var isVisible = false
    init() { Self.latest = self }
    func show() { isVisible = true }
    func close() { isVisible = false }
}

@MainActor
enum AudioEvents {
    static var log: [String] = []
}

@MainActor
final class DictationAudioDucker {
    func begin() { AudioEvents.log.append("duck") }
    func end() { AudioEvents.log.append("fade up") }
    func restoreImmediately() { AudioEvents.log.append("restore") }
}

@MainActor
final class DictationCueRunner {
    enum Cue { case start, stop }

    func play(_ cue: Cue) { AudioEvents.log.append(cue == .start ? "start cue" : "stop cue") }
}

@MainActor
final class ClipboardManager {
    static let internalType = NSPasteboard.PasteboardType("com.tinycast.internal")
    func prepareForTinycastPasteboardMutation() {}
    func synchronizeAfterTinycastPasteboardMutation(changeCount: Int) {}
    func pauseCapture() {}
    func resumeCapture() {}
}

enum Permissions {
    @discardableResult
    static func ensureAccessibility() -> Bool { false }
    static func isAccessibilityTrusted() -> Bool { false }
}

@MainActor
enum Paster {
    static let tinycastEventTag: Int64 = 0x54494E59
    static var copies: [String] = []
    static func copyPlainText(_ text: String) { copies.append(text) }
    static func postCommandV(toPid pid: pid_t? = nil) {}
    static func postCommandC(toPid pid: pid_t? = nil) {}
}

enum DialogTone { case danger }
