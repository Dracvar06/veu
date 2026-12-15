import AppKit
import SwiftUI

/// What you see while dictating. On a screen with a notch it grows out of the notch
/// (like boringNotch); elsewhere it's a small glass pill under the menu bar.
/// It exists only while Veu is busy, and is marked so Mission Control ignores it.
final class Indicator {
    enum State: Equatable { case listening, handsFree, command, writing, message(String), result(String), lecture, saved(String)
        /// "Add this word?" after you corrected a dictation: word, how it was written.
        case suggest(String, String)
        /// Ask Veu's answer; `canReplace` when you had text selected.
        case answer(String, canReplace: Bool)
    }

    let model = IndicatorModel()
    private var panel: NotchPanel?
    private var timer: Timer?
    private var hideWork: DispatchWorkItem?
    var levelSource: () -> Float = { 0 }

    var onPauseToggle: () -> Void {
        get { model.onPauseToggle }
        set { model.onPauseToggle = newValue }
    }
    var onStop: () -> Void {
        get { model.onStop }
        set { model.onStop = newValue }
    }
    var onCopy: () -> Void {
        get { model.onCopy }
        set { model.onCopy = newValue }
    }
    var onReplace: () -> Void {
        get { model.onReplace }
        set { model.onReplace = newValue }
    }
    var onDismiss: () -> Void {
        get { model.onDismiss }
        set { model.onDismiss = newValue }
    }
    var onAddWord: () -> Void {
        get { model.onAddWord }
        set { model.onAddWord = newValue }
    }

    /// Offers to add a word you corrected. Goes away by itself after 20 s.
    func suggest(word: String, heardAs: String) {
        show(.suggest(word, heardAs))
        let work = DispatchWorkItem { [weak self] in
            if case .suggest = self?.model.state { self?.hide() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }
    /// "Lecture saved" with a Copy button. Stays until you copy or close it (✕ or Esc).
    func saved(_ name: String) { show(.saved(name)) }

    /// Text that had nowhere to go, with a Copy button. Stays until you copy or close it.
    func offer(_ text: String) { show(.result(text)) }

    /// True while a Copy card is waiting for you.
    var isShowingCard: Bool {
        guard panel?.isVisible == true else { return false }
        switch model.state {
        case .result, .saved, .suggest, .answer: return true
        default: return false
        }
    }

    /// True while Ask Veu's card is open: asking now is a follow-up.
    var isShowingAnswer: Bool {
        guard panel?.isVisible == true, model.open, case .answer = model.state else { return false }
        return true
    }

    /// True while the keyboard goes to the card's text box.
    var isTyping: Bool { panel?.isVisible == true && panel?.isKeyWindow == true }

    /// Puts the cursor in the card's text box. Your app stays in front (like Spotlight).
    func startTyping() {
        guard let panel, case .answer = model.state else { return }
        panel.canType = true
        panel.makeKey()
        model.focusInput += 1
    }

    /// Gives the keyboard back to your app (a window that's hidden can't keep it).
    private func stopTyping() {
        guard let panel else { return }
        let had = panel.isKeyWindow
        panel.canType = false
        if had {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    func show(_ state: State) {
        hideWork?.cancel()
        if case .answer = state { panel?.canType = true } else { stopTyping() }
        let wasHidden = panel?.isVisible != true
        if wasHidden {
            model.startedAt = Date()
            model.pausedTotal = 0
            model.pausedAt = nil
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if case .answer = state { panel.canType = true }
        // The size depends on what's *about* to show. Growing an open window keeps its top centre.
        let big = model.hasChat(in: state)
        if !wasHidden, big, !isBig { layout(panel, big: true) }
        if wasHidden {
            layout(panel, big: big)
            model.open = false
            panel.orderFrontRegardless()
            FixedLayer.pin(panel)  // stays over the notch when you swipe between desktops
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { self.model.open = true }
            }
        }
        if !wasHidden, !model.open {  // it was just closing: open it again
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { model.open = true }
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.state = state }
        // Buttons are clickable only while controls are showing, and only on the black shape:
        // the rest of the window lets clicks through to the menu bar and apps underneath.
        switch state {
        case .handsFree, .result, .lecture, .saved, .suggest, .answer: wantsClicks = true
        default: wantsClicks = false
        }
        watchMouse()
        updateClickThrough()
        if state != .lecture { model.hover = false; model.lectureNote = nil }

        timer?.invalidate()
        timer = nil
        if state == .listening || state == .handsFree || state == .command || state == .lecture {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.model.push(self.model.paused ? 0 : self.levelSource())
            }
        }
    }

    /// Opens the lecture controls with a message until you press Resume or Stop.
    func lectureNote(_ text: String?) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { model.lectureNote = text }
    }

    /// Live text while you speak (empty hides the row).
    func setLive(_ text: String) {
        guard panel?.isVisible == true else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { model.live = text }
    }

    func setPaused(_ paused: Bool) {
        if paused, model.pausedAt == nil { model.pausedAt = Date() }
        if !paused, let at = model.pausedAt {
            model.pausedTotal += Date().timeIntervalSince(at)
            model.pausedAt = nil
        }
        withAnimation(.easeOut(duration: 0.2)) { model.paused = paused }
    }

    /// Shows a short message, then hides.
    func flash(_ text: String, seconds: Double = 1.6) {
        show(.message(text))
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        guard let panel, panel.isVisible else { return }
        withAnimation(.easeIn(duration: 0.18)) { model.open = false }
        let work = DispatchWorkItem { [weak self] in
            panel.orderOut(nil)
            self?.model.reset()
            self?.stopWatchingMouse()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    // MARK: Clicks only on the visible shape

    private var wantsClicks = false
    private var mouseMonitors: [Any] = []

    /// Follows the mouse while the indicator is up, so the window takes clicks only when the
    /// pointer is over the black shape (a window that accepts clicks takes them everywhere,
    /// even where it's see-through, which blocked the menu-bar icons next to the notch).
    private func watchMouse() {
        guard mouseMonitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            self?.updateClickThrough()
        }) { mouseMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            self?.updateClickThrough()
            return event
        }) { mouseMonitors.append(local) }
    }

    private func stopWatchingMouse() {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors.removeAll()
    }

    /// The black shape on screen (screen coordinates), with a little margin.
    var shapeOnScreen: NSRect? {
        guard let panel, model.shapeFrame.width > 0 else { return nil }
        let f = model.shapeFrame
        return NSRect(x: panel.frame.minX + f.minX, y: panel.frame.maxY - f.maxY,
                      width: f.width, height: f.height).insetBy(dx: -4, dy: -4)
    }

    func updateClickThrough() {
        guard let panel else { return }
        let inside = wantsClicks && (shapeOnScreen?.contains(NSEvent.mouseLocation) ?? false)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        // The window may stop hearing the mouse before SwiftUI sees it leave.
        if !inside, model.hover {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { model.hover = false }
        }
    }

    private func makePanel() -> NotchPanel {
        let panel = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)  // above the menu bar and boringNotch
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        // .stationary + .ignoresCycle keep it out of Mission Control and window lists.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let host = ClickThroughHostingView(rootView: IndicatorView(model: model))
        host.sizingOptions = []  // or SwiftUI resizes the window from its left edge, off centre
        panel.contentView = host
        return panel
    }

    /// Picks the screen you're working on and sizes the panel around its notch (if it has one).
    private var isBig = false

    private func layout(_ panel: NSPanel, big: Bool) {
        isBig = big
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let inset = screen.safeAreaInsets.top
        if Prefs.shared.placement == .automatic, inset > 0,
           let left = screen.auxiliaryTopLeftArea?.width, let right = screen.auxiliaryTopRightArea?.width {
            // Exactly as tall as the menu bar: `inset` is a point short of it (a thin bright line shows),
            // and a point more sticks out below. With no menu bar (full screen), `inset` + 1 is the same.
            let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            let height = menuBar >= inset && menuBar < inset + 8 ? menuBar : inset + 1
            model.notch = CGSize(width: screen.frame.width - left - right, height: height)
        } else {
            model.notch = nil
        }
        model.measureChat()
        let size = model.panelSize(big: big)
        let y = model.notch != nil ? screen.frame.maxY - size.height : screen.visibleFrame.maxY - size.height - 4
        panel.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: y, width: size.width, height: size.height),
                       display: true)
    }
}

/// The notch's window. It can take the keyboard only while a card with a text box is open.
final class NotchPanel: NSPanel {
    var canType = false
    override var canBecomeKey: Bool { canType }

    /// Veu has no Edit menu, so the usual shortcuts are handled here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let action: Selector
        switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("c", .command): action = #selector(NSText.copy(_:))
        case ("v", .command): action = #selector(NSText.paste(_:))
        case ("x", .command): action = #selector(NSText.cut(_:))
        case ("a", .command): action = #selector(NSText.selectAll(_:))
        case ("z", .command): action = Selector(("undo:"))
        case ("z", [.command, .shift]): action = Selector(("redo:"))
        default: return false
        }
        return NSApp.sendAction(action, to: nil, from: self)
    }
}

/// Lets the pause/stop buttons work on the first click without taking focus from your app.
final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class IndicatorModel: ObservableObject {
    @Published var state: Indicator.State = .listening
    @Published var open = false
    @Published var paused = false
    /// Smoothed loudness, 0...1.
    @Published var level: CGFloat = 0
    /// The physical notch, or nil on screens without one.
    @Published var notch: CGSize?

    var startedAt = Date()
    var pausedTotal: TimeInterval = 0
    var pausedAt: Date?
    var onPauseToggle: () -> Void = {}
    var onStop: () -> Void = {}
    var onCopy: () -> Void = {}
    var onDismiss: () -> Void = {}
    var onAddWord: () -> Void = {}
    var onReplace: () -> Void = {}
    /// Your yes (true) or no to something your assistant asked about: the turn, then the approval's id.
    var onApprove: (UUID, Int, Approval.Answer) -> Void = { _, _, _ in }
    /// Yes or No to a question Veu asked: sent as your next message.
    var onReply: (String) -> Void = { _ in }
    /// What Whisper has heard so far (rough; the final text is written when you stop).
    @Published var live = ""
    /// Lectures keep the notch small; hovering shows Pause and Stop.
    @Published var hover = false
    /// Where the visible shape is inside the window (top-left origin), for click-through.
    var shapeFrame: CGRect = .zero
    /// Keeps the lecture controls open with a message (e.g. after the Mac slept).
    @Published var lectureNote: String?

    static let side: CGFloat = 78       // width of each "ear" next to the notch
    static let controlsHeight: CGFloat = 44
    static let liveHeight: CGFloat = 46
    static let chatMaxHeight: CGFloat = 260
    static let answerSide: CGFloat = 150  // wider "ears" so answers have room

    /// Where Ask Veu's answer came from, so it's always clear when something left the Mac.
    @Published var answerSource = ""
    /// The open Ask Veu conversation, and the question being answered right now.
    @Published var turns: [AskTurn] = [] { didSet { measureChat() } }
    @Published var pending: String? { didSet { measureChat(); if pending == nil { waitNote = nil } } }
    /// Under the question while it waits, when the answer takes long (a model on this Mac loading).
    @Published var waitNote: String? { didSet { measureChat() } }
    /// Recording or answering a question (the card stays open during a follow-up).
    @Published var asking = false
    /// The keys for a follow-up, shown on the card.
    var askKeys = ""
    private(set) var chatHeight: CGFloat = 0
    /// What you're writing in the card's text box, and how tall the box is for it.
    @Published var draft = "" { didSet { measureChat() } }
    private(set) var inputHeight: CGFloat = 46
    static let inputMaxHeight: CGFloat = 100
    /// Goes up each time the text box should get the cursor.
    @Published var focusInput = 0
    /// Text is selected in your app: the question is about it.
    @Published var aboutSelection = false
    /// The card's paste button: "Replace" the selected text, or "Insert" where the cursor is.
    var pasteTitle = ""
    var onSend: () -> Void = {}
    var onType: () -> Void = {}

    func hasChat(in state: Indicator.State) -> Bool {
        switch state {
        case .answer: return true
        case .command, .writing: return asking && (!turns.isEmpty || pending != nil)
        default: return false
        }
    }
    var showsChat: Bool { hasChat(in: state) }

    var chatWidth: CGFloat { notch.map { $0.width + 2 * Self.answerSide - 44 } ?? 320 }

    /// The card is as tall as the conversation, up to a limit (then it scrolls).
    func measureChat() {
        func height(_ text: String, width: CGFloat) -> CGFloat {
            let base = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 12.5) } ?? base
            return ceil(NSAttributedString(string: text, attributes: [.font: font])
                .boundingRect(with: NSSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        }
        inputHeight = min(Self.inputMaxHeight, max(16, height(draft, width: chatWidth - 64)) + 30)
        guard !turns.isEmpty || pending != nil else { chatHeight = 0; return }
        var total: CGFloat = 12
        for t in turns {
            total += height(t.question, width: chatWidth - 64) + 10 + 8 + height(t.answer, width: chatWidth - 6) + 12
            if let w = t.warning { total += height(w, width: chatWidth - 6) + 8 }
            if t.yesNo == true, t.id == turns.last?.id, pending == nil { total += 26 + 8 }
            for a in t.approvals ?? [] {
                total += height(a.what, width: chatWidth - 26) + min(6 * 15, height(a.detail, width: chatWidth - 26))
                    + (a.why.isEmpty ? 0 : height(a.why, width: chatWidth - 26)) + (a.after == nil ? 0 : 16)
                    + (a.outcome.map { height($0, width: chatWidth - 26) } ?? (26 + (a.canAlways == true ? 22 : 0))) + 40
            }
        }
        if let pending { total += height(pending, width: chatWidth - 64) + 10 + 12 + (waitNote == nil ? 0 : 20) }
        chatHeight = min(Self.chatMaxHeight, total)
    }

    func panelSize(big: Bool) -> CGSize {
        if let notch {
            return CGSize(width: notch.width + 2 * (big ? Self.answerSide : Self.side) + 40,
                          height: notch.height + Self.controlsHeight + Self.liveHeight + (big ? Self.chatMaxHeight + Self.inputMaxHeight : 0) + 20)
        }
        return big ? CGSize(width: 390, height: 160 + Self.chatMaxHeight + Self.inputMaxHeight) : CGSize(width: 270, height: 140)
    }

    func elapsed(at date: Date) -> TimeInterval {
        let pausedNow = pausedAt.map { date.timeIntervalSince($0) } ?? 0
        return max(0, date.timeIntervalSince(startedAt) - pausedTotal - pausedNow)
    }

    func push(_ value: Float) {
        let target = CGFloat(min(1, max(0, value)))
        // Rise fast, fall slowly, so the bars feel alive but calm.
        level = target > level ? level + (target - level) * 0.6 : level + (target - level) * 0.15
    }

    /// The end of the live text, about two lines' worth, cut at a word.
    var liveTail: String {
        let text = live.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        guard text.count > 100 else { return text }
        var tail = String(text.suffix(100))
        if let space = tail.firstIndex(of: " ") { tail = String(tail[tail.index(after: space)...]) }
        return "…" + tail
    }

    var showsLive: Bool {
        guard !live.isEmpty else { return false }
        switch state {
        case .listening, .handsFree, .command: return true
        default: return false
        }
    }

    func reset() {
        live = ""
        turns = []
        pending = nil
        draft = ""
        aboutSelection = false
        asking = false
        level = 0
        paused = false
        state = .listening
    }
}

/// Brand colours, same as the app icon.
enum Brand {
    static let red = Color(red: 0.93, green: 0.20, blue: 0.16)
    static let gold = Color(red: 1.00, green: 0.80, blue: 0.25)
}

struct IndicatorView: View {
    @ObservedObject var model: IndicatorModel
    @FocusState private var inputFocused: Bool
    /// Approvals whose whole draft is shown.
    @State private var expanded: Set<String> = []

    private var showsInput: Bool {
        if case .answer = model.state { return true }
        return false
    }

    var body: some View {
        Group {
            if let notch = model.notch { notchBody(notch) } else { pillBody }
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: Notch version

    private var showsSecondRow: Bool {
        switch model.state {
        case .handsFree, .message, .result, .saved, .suggest, .answer: return true
        case .lecture: return model.hover || model.lectureNote != nil
        default: return false
        }
    }

    private func notchBody(_ notch: CGSize) -> some View {
        let side = model.showsChat ? IndicatorModel.answerSide : IndicatorModel.side
        let width = model.open ? notch.width + 2 * side : notch.width
        let rows = (showsSecondRow ? IndicatorModel.controlsHeight : 0) + (model.showsLive ? IndicatorModel.liveHeight : 0)
            + (model.showsChat ? model.chatHeight : 0) + (showsInput ? model.inputHeight : 0)
        let height = model.open ? notch.height + rows : notch.height
        return VStack(spacing: 0) {
            ZStack(alignment: .top) {
                NotchShape(topCornerRadius: 8, bottomCornerRadius: showsSecondRow || model.showsLive || model.showsChat ? 22 : 14)
                    .fill(Color.black)
                    .frame(width: width + 16, height: height)
                    .shadow(color: .black.opacity(model.open ? 0.35 : 0), radius: 10, y: 4)
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        bars.frame(width: side, alignment: .center)
                        Spacer(minLength: notch.width)
                        rightSide.frame(width: side, alignment: .center)
                    }
                    .frame(width: notch.width + 2 * side, height: notch.height)
                    if model.showsChat { chatView.frame(width: model.chatWidth, height: model.chatHeight) }
                    if showsInput { input.frame(width: model.chatWidth, height: model.inputHeight) }
                    if model.showsLive {
                        liveText.frame(width: notch.width + 2 * side - 40, height: IndicatorModel.liveHeight)
                    }
                    if showsSecondRow { secondRow.frame(height: IndicatorModel.controlsHeight) }
                }
                .opacity(model.open ? 1 : 0)
            }
            .frame(width: width + 16, height: height, alignment: .top)
            .clipped()
            .reportShapeFrame(to: model)
            .contentShape(Rectangle())
            .onHover { inside in
                guard model.state == .lecture else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { model.hover = inside }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var rightSide: some View {
        switch model.state {
        case .listening, .handsFree, .lecture:
            timerText
        case .saved:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.green)
        case .command:
            Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.gold)
        case .writing:
            Image(systemName: "text.cursor").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                .symbolEffect(.pulse)
        case .suggest:
            Image(systemName: "character.book.closed").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.gold)
        case .result:
            Image(systemName: "text.quote").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
        case .message:
            Image(systemName: "info.circle").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
        case .answer:
            Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.gold)
        }
    }

    /// The Ask Veu conversation: your questions on the right, answers on the left.
    private var chatView: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.turns) { turn in
                        VStack(alignment: .leading, spacing: 8) {
                            question(turn.question)
                            if let warning = turn.warning {
                                Text(warning).font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Brand.gold).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Text(turn.answer)
                                .foregroundStyle(.white.opacity(0.92))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            ForEach(turn.approvals ?? []) { approval($0, in: turn.id) }
                            if turn.yesNo == true, turn.id == model.turns.last?.id, model.pending == nil {
                                HStack(spacing: 8) {
                                    CopyButton(title: L("Yes"), symbol: "checkmark") { model.onReply(L("Yes")) }
                                    CopyButton(title: L("No"), symbol: "xmark", tint: .white.opacity(0.16)) { model.onReply(L("No")) }
                                }
                            }
                        }
                        .id(turn.id)
                    }
                    if let pending = model.pending {
                        VStack(alignment: .leading, spacing: 6) {
                            question(pending)
                            if let note = model.waitNote {
                                Text(note).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.5))
                            }
                        }.id("pending")
                    }
                }
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .padding(.vertical, 6)
            }
            .onAppear { scroll.scrollTo(model.turns.last?.id, anchor: .top) }
            .onChange(of: model.turns.last?.id) { _, id in withAnimation { scroll.scrollTo(id, anchor: .top) } }
            .onChange(of: model.pending) { _, p in if p != nil { withAnimation { scroll.scrollTo("pending", anchor: .bottom) } } }
        }
    }

    /// Something your assistant waits for your yes to: what, the exact change, why it asks, and the two buttons.
    private func approval(_ a: Approval, in turn: UUID) -> some View {
        let key = "\(turn)-\(a.id)", long = a.detail.count > 300 || a.detail.filter({ $0 == "\n" }).count > 5
        return VStack(alignment: .leading, spacing: 6) {
            Text(a.what).fontWeight(.semibold).foregroundStyle(.white.opacity(0.95))
            if !a.detail.isEmpty {
                Text(a.detail)
                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(expanded.contains(key) ? nil : 6)
                    .textSelection(.enabled)
                if long {
                    Button(expanded.contains(key) ? L("Show less") : L("Show all")) {
                        if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
                        model.measureChat()
                    }
                    .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(Brand.gold)
                }
            }
            if !a.why.isEmpty { Text(a.why).font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.5)) }
            if let after = a.after { Text(after).font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.4)) }
            if let outcome = a.outcome {
                Text(outcome).foregroundStyle(.white.opacity(0.9)).textSelection(.enabled)
            } else if a.sending == true {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text(L("Sending…")).foregroundStyle(.white.opacity(0.6)) }.frame(height: 26)
            } else {
                HStack(spacing: 8) {
                    CopyButton(title: L("Accept"), symbol: "checkmark") { model.onApprove(turn, a.id, .yes) }
                    CopyButton(title: L("Change"), symbol: "pencil", tint: .white.opacity(0.16)) { model.onApprove(turn, a.id, .edit) }
                    CopyButton(title: L("Deny"), symbol: "xmark", tint: .white.opacity(0.16)) { model.onApprove(turn, a.id, .no) }
                }
                if a.canAlways == true {
                    Button { model.onApprove(turn, a.id, .always) } label: {
                        Label(a.alwaysLabel ?? L("Yes, and don't ask again"), systemImage: "checkmark.circle")
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(Brand.gold)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.08)))
    }

    private func question(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.14)))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 40)
    }

    /// Write to Veu instead of talking. Return sends; Shift + Return starts a new line.
    private var input: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("", text: $model.draft,
                      prompt: Text(model.aboutSelection ? L("Ask about the selected text…") : L("Write to Veu…"))
                          .foregroundStyle(.white.opacity(0.4)), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.95))
                .tint(Brand.gold)
                .lineLimit(1...4)
                .focused($inputFocused)
                .onKeyPress(keys: [.return]) { press in
                    if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {  // a new line
                        NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                        return .handled
                    }
                    model.onSend()
                    return .handled
                }
                .onSubmit { model.onSend() }
                .padding(.bottom, 1)
            Button { model.onSend() } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 18))
                    .foregroundStyle(canSend ? Brand.gold : .white.opacity(0.25))
            }
            .buttonStyle(.plain).disabled(!canSend).help(L("Send"))
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.1)))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.onType() })
        .onChange(of: model.focusInput) { _, _ in focusInput() }
        .onAppear { if model.focusInput > 0 { focusInput() } }
    }

    private var canSend: Bool { !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// (A moment later: the box may be appearing and the window getting the keyboard right now.)
    private func focusInput() {
        DispatchQueue.main.async { inputFocused = true }
    }

    private func answerButtons(canReplace: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                if !model.turns.isEmpty { Text(model.answerSource).foregroundStyle(.white.opacity(0.6)) }
                if !model.askKeys.isEmpty { Text(Lf("Hold %@ to talk", model.askKeys)).foregroundStyle(.white.opacity(0.4)) }
            }
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.leading, 10)
            Spacer(minLength: 0)
            if canReplace {
                CopyButton(title: model.pasteTitle, symbol: "arrow.2.squarepath") { model.onReplace() }
            }
            if !model.turns.isEmpty { CopyButton { model.onCopy() } }
            CloseButton { model.onDismiss() }
        }
    }

    @ViewBuilder private var secondRow: some View {
        switch model.state {
        case .handsFree, .lecture:
            HStack(spacing: 10) {
                Text(model.state == .lecture ? (model.lectureNote ?? (model.paused ? L("Lecture paused") : L("Recording lecture")))
                     : (model.paused ? L("Paused") : L("Listening")))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                ControlButton(symbol: model.paused ? "play.fill" : "pause.fill",
                              help: model.paused ? L("Resume") : L("Pause"), tint: .white.opacity(0.16)) { model.onPauseToggle() }
                ControlButton(symbol: "stop.fill", help: L("Stop and write"), tint: Brand.red) { model.onStop() }
            }
            .padding(.horizontal, 22)
        case .message(let text):
            Text(text)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 18)
        case .result(let text):
            HStack(spacing: 10) {
                Text(text)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                CopyButton { model.onCopy() }
                CloseButton { model.onDismiss() }
            }
            .padding(.leading, 22).padding(.trailing, 12)
        case .saved(let name):
            HStack(spacing: 10) {
                Text(name)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                CopyButton(title: L("Copy text")) { model.onCopy() }
                CloseButton { model.onDismiss() }
            }
            .padding(.leading, 22).padding(.trailing, 12)
        case .answer(_, let canReplace):
            answerButtons(canReplace: canReplace).padding(.horizontal, 12)
        case .suggest(let word, let heardAs):
            HStack(spacing: 10) {
                Text(Lf("“%@” for “%@”?", word, heardAs))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(L("Add it to your words"))
                CopyButton(title: L("Add to words"), symbol: "character.book.closed") { model.onAddWord() }
                CloseButton { model.onDismiss() }
            }
            .padding(.leading, 22).padding(.trailing, 12)
        default:
            EmptyView()
        }
    }

    /// The words heard so far, growing as you speak.
    private var liveText: some View {
        Text(model.liveTail)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.88))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.bottom, 8)
            .animation(.easeOut(duration: 0.15), value: model.live)
    }

    private var timerText: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let s = Int(model.elapsed(at: context.date))
            HStack(spacing: 5) {
                Circle().fill(model.paused ? Color.white.opacity(0.4) : Brand.red).frame(width: 6, height: 6)
                Text(String(format: "%d:%02d", s / 60, s % 60))
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
    }

    // MARK: Pill version (screens without a notch)

    private var pillBody: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                bars
                Text(pillLabel)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.75)
                if model.state == .listening || model.state == .handsFree || model.state == .lecture { timerText }
            }
            if model.showsChat { chatView.frame(width: model.chatWidth, height: model.chatHeight) }
            if showsInput { input.frame(width: model.chatWidth, height: model.inputHeight) }
            if model.showsLive { liveText.frame(width: 230, height: IndicatorModel.liveHeight) }
            if case .result = model.state {
                HStack { CopyButton { model.onCopy() }; CloseButton { model.onDismiss() } }
            }
            if case .saved = model.state {
                HStack { CopyButton(title: L("Copy text")) { model.onCopy() }; CloseButton { model.onDismiss() } }
            }
            if case .answer(_, let canReplace) = model.state { answerButtons(canReplace: canReplace).frame(width: model.chatWidth) }
            if case .suggest = model.state {
                HStack { CopyButton(title: L("Add to words"), symbol: "character.book.closed") { model.onAddWord() }; CloseButton { model.onDismiss() } }
            }
            if model.state == .handsFree || model.state == .lecture {
                HStack(spacing: 8) {
                    ControlButton(symbol: model.paused ? "play.fill" : "pause.fill", help: model.paused ? L("Resume") : L("Pause"),
                                  tint: .white.opacity(0.16)) { model.onPauseToggle() }
                    ControlButton(symbol: "stop.fill", help: L("Stop and write"), tint: Brand.red) { model.onStop() }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.black.opacity(0.78))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.1)))
                .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
        }
        .reportShapeFrame(to: model)
        .scaleEffect(model.open ? 1 : 0.85)
        .opacity(model.open ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 4)
    }

    private var pillLabel: String {
        switch model.state {
        case .listening, .handsFree: return model.paused ? L("Paused") : L("Listening")
        case .lecture: return model.paused ? L("Lecture paused") : L("Lecture")
        case .command: return L("Veu")
        case .writing: return L("Writing…")
        case .message(let text), .result(let text), .saved(let text): return text
        case .suggest(let word, let heardAs): return Lf("“%@” for “%@”?", word, heardAs)
        case .answer: return L("Veu")
        }
    }

    // MARK: The four bars (same as the icon)

    private var bars: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isMoving)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule().fill(barColor).frame(width: 3.5, height: barHeight(i, t: t))
                }
            }
            .frame(width: 24, height: 18)
        }
    }

    private var isMoving: Bool {
        switch model.state {
        case .message, .result, .saved, .suggest: return false
        default: break
        }
        return !model.paused
    }

    private var barColor: Color {
        switch model.state {
        case .command: return Brand.gold
        case .message, .result, .saved, .suggest: return .white.opacity(0.45)
        default: return model.paused ? .white.opacity(0.45) : Brand.red
        }
    }

    private static let shape: [CGFloat] = [0.55, 1.0, 0.78, 0.42]

    private func barHeight(_ i: Int, t: TimeInterval) -> CGFloat {
        let base = Self.shape[i]
        if model.paused { return 18 * base * 0.35 }
        switch model.state {
        case .listening, .handsFree, .command, .lecture:
            let wobble = 0.85 + 0.15 * sin(t * 9 + Double(i) * 1.7)
            return max(4, 18 * base * (0.38 + 0.62 * model.level) * wobble)
        case .writing:
            return max(3.5, 18 * base * (0.4 + 0.6 * (1 + sin(t * 5 - Double(i) * 0.9)) / 2))
        case .message, .result, .saved, .suggest, .answer:
            return 18 * base * 0.35
        }
    }
}

/// "Copy" button for text that had nowhere to go.
struct CopyButton: View {
    var title = L("Copy")
    var symbol = "doc.on.doc"
    var tint = Brand.red
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 11).frame(height: 26)
                .background(Capsule().fill(tint).brightness(hover ? 0.1 : 0))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hover = $0 }
    }
}

/// Small ✕ that closes a Copy card.
struct CloseButton: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(hover ? 0.95 : 0.6))
                .frame(width: 24, height: 24)
                .background(Circle().fill(.white.opacity(hover ? 0.16 : 0.08)))
        }
        .buttonStyle(.plain)
        .help(L("Close (Esc)"))
        .onHover { hover = $0 }
    }
}

/// Round pause/stop button for the notch.
struct ControlButton: View {
    let symbol: String
    let help: String
    let tint: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 26)
                .background(Capsule().fill(tint).brightness(hover ? 0.12 : 0))
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}

/// The black shape that hangs from the top of the screen: a rounded rectangle whose top
/// corners flare outwards ("ears") so it melts into the menu bar.
struct NotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set { topCornerRadius = newValue.first; bottomCornerRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let ear = topCornerRadius
        // The body sits `ear` in from each side; the ears fill the gap at the top.
        let body = CGRect(x: r.minX + ear, y: r.minY, width: r.width - 2 * ear, height: r.height)
        var p = Path(roundedRect: body, cornerRadii: RectangleCornerRadii(
            topLeading: 0, bottomLeading: bottomCornerRadius, bottomTrailing: bottomCornerRadius, topTrailing: 0),
            style: .continuous)
        for (edge, inward) in [(r.minX, ear), (r.maxX, -ear)] {
            var e = Path()
            e.move(to: CGPoint(x: edge, y: r.minY))
            e.addLine(to: CGPoint(x: edge + inward, y: r.minY))
            e.addLine(to: CGPoint(x: edge + inward, y: r.minY + ear))
            e.addArc(center: CGPoint(x: edge, y: r.minY + ear), radius: ear,
                     startAngle: .degrees(inward > 0 ? 0 : 180), endAngle: .degrees(-90), clockwise: inward > 0)
            e.closeSubpath()
            p.addPath(e)
        }
        return p
    }
}

/// The menu-bar icon: the same four bars, drawn small. Red while you're recording.
enum MenuIcon {
    static func image(recording: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 16)
        let heights: [CGFloat] = [0.50, 1.0, 0.74, 0.38]
        let image = NSImage(size: size, flipped: false) { rect in
            let color: NSColor = recording ? NSColor(srgbRed: 0.88, green: 0.16, blue: 0.14, alpha: 1) : .black
            color.setFill()
            let barWidth: CGFloat = 2.6
            let gap: CGFloat = 1.9
            let total = 4 * barWidth + 3 * gap
            var x = (rect.width - total) / 2
            for h in heights {
                let height = max(barWidth, h * 13)
                let bar = NSRect(x: x, y: (rect.height - height) / 2, width: barWidth, height: height)
                NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
                x += barWidth + gap
            }
            return true
        }
        image.isTemplate = !recording
        image.accessibilityDescription = "Veu"
        return image
    }
}

private extension View {
    /// Tells the model where this view sits in the window, so only it takes clicks.
    func reportShapeFrame(to model: IndicatorModel) -> some View {
        background(GeometryReader { g in
            let frame = g.frame(in: .global)
            Color.clear
                .onAppear { model.shapeFrame = frame }
                .onChange(of: frame) { _, new in model.shapeFrame = new }
        })
    }
}
