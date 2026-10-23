import AppKit
import SwiftUI
import MeatcheckCore

/// Color communicates the same evidence rule as the mood label; it is not a thinking score.
enum PetColors {
    static func body(_ mood: BuddyMood) -> Color {
        switch mood {
        case .ready: return Color(red: 0.82, green: 0.78, blue: 0.92)
        case .observing: return Color(red: 0.68, green: 0.83, blue: 0.88)
        case .paused: return Color(red: 0.66, green: 0.73, blue: 0.81)
        case .driving: return Color(red: 0.65, green: 0.85, blue: 0.67)
        case .passenger: return Color(red: 0.94, green: 0.53, blue: 0.43)
        case .cruise: return Color(red: 0.95, green: 0.78, blue: 0.50)
        }
    }
}

/// Native input keeps a drag distinct from a click without making the editor active.
private struct PetInput: NSViewRepresentable {
    var label: String
    var click: () -> Void
    var menu: () -> NSMenu
    var hover: (Bool) -> Void

    final class InputView: NSView {
        var click: () -> Void = {}
        var menuProvider: () -> NSMenu = { NSMenu() }
        var hover: (Bool) -> Void = { _ in }
        private var tracking: NSTrackingArea?
        private var downPoint = NSPoint.zero
        private var downOrigin = NSPoint.zero
        private var dragging = false

        override var isOpaque: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            tracking = area; addTrackingArea(area)
        }
        override func mouseEntered(with event: NSEvent) { hover(true) }
        override func mouseExited(with event: NSEvent) { hover(false) }
        override func mouseDown(with event: NSEvent) {
            downPoint = NSEvent.mouseLocation; downOrigin = window?.frame.origin ?? .zero; dragging = false
        }
        override func mouseDragged(with event: NSEvent) {
            let location = NSEvent.mouseLocation
            let dx = location.x - downPoint.x; let dy = location.y - downPoint.y
            guard dragging || hypot(dx, dy) > 3 else { return }
            dragging = true
            window?.setFrameOrigin(NSPoint(x: downOrigin.x + dx, y: downOrigin.y + dy))
        }
        override func mouseUp(with event: NSEvent) {
            if dragging {
                if let window, let screen = window.screen {
                    let area = screen.visibleFrame
                    window.setFrameOrigin(NSPoint(x: min(max(window.frame.minX, area.minX), area.maxX - window.frame.width),
                                                  y: min(max(window.frame.minY, area.minY), area.maxY - window.frame.height)))
                    window.saveFrame(usingName: "MeatcheckPet")
                }
            } else { click() }
        }
        override func rightMouseDown(with event: NSEvent) {
            NSMenu.popUpContextMenu(menuProvider(), with: event, for: self)
        }
        override func accessibilityPerformPress() -> Bool { click(); return true }
        override func accessibilityPerformShowMenu() -> Bool {
            menuProvider().popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: bounds.midY), in: self)
            return true
        }
    }
    func makeNSView(context: Context) -> InputView {
        let view = InputView()
        view.setAccessibilityElement(true); view.setAccessibilityRole(.button)
        view.setAccessibilityHelp("Click for usage and reviews. Drag to move. Right-click for controls.")
        return view
    }
    func updateNSView(_ view: InputView, context: Context) {
        view.click = click; view.menuProvider = menu; view.hover = hover
        view.setAccessibilityLabel(label)
    }
}

struct PetView: View {
    @ObservedObject var store: AppStore
    let toggleSummary: () -> Void
    let contextMenu: () -> NSMenu
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var breathing = false

    private var status: Color {
        if store.storageError != nil || store.usageError != nil || store.gitError != nil || store.conversationError != nil { return .orange }
        if store.session == nil || store.paused { return .gray }
        if store.session?.pendingCheck != nil { return .yellow }
        return .green
    }
    private var shortMood: String {
        if store.storageError != nil || store.usageError != nil || store.gitError != nil || store.conversationError != nil { return "Needs attention" }
        return store.mood.title
    }
    var body: some View {
        VStack(spacing: 1) {
            Text(shortMood)
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.regularMaterial, in: Capsule())
                .opacity(hovering ? 1 : 0)
                .frame(height: 26)
                .accessibilityHidden(true)
            ZStack(alignment: .bottomTrailing) {
                BuddyFace(mood: store.mood)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: store.mood)
                    .shadow(color: .black.opacity(0.17), radius: 2, y: 2)
                    .offset(y: breathing && !reduceMotion ? -2 : 0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 2.5).repeatForever(autoreverses: true), value: breathing)
                Circle().fill(status).frame(width: 6, height: 6).padding(.trailing, 6).padding(.bottom, 2)
            }.frame(width: 90, height: 84)
                .overlay {
                    PetInput(label: "Meatcheck pet. \(shortMood)", click: toggleSummary, menu: contextMenu, hover: { hovering = $0 })
                }
        }
        .frame(width: 120, height: 132)
        .onAppear { breathing = !reduceMotion }
        .onChange(of: reduceMotion) { breathing = !$0 }
        .alert("Meatcheck", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
            Button("OK") { store.notice = nil }
        } message: { Text(store.notice ?? "") }
    }
}

struct PetSummaryView: View {
    @ObservedObject var store: AppStore
    let showDetails: (DetailTab) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("meatcheck").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(store.session == nil ? "Not tracking" : (store.paused ? "Paused" : "Live"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(store.mood.title).font(.system(size: 18, weight: .semibold))
                Text(store.caption).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let session = store.session {
                HStack(spacing: 5) {
                    Circle().fill(PetColors.body(store.mood)).frame(width: 6, height: 6)
                    Text("Color reflects recent chat evidence").foregroundStyle(.secondary)
                }.font(.system(size: 10.5))
                Label(session.projectName, systemImage: "folder")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).help(session.projectPath)
                HStack {
                    metric("Tokens", store.data.codexDirectory == nil ? "—" : Display.count(session.usage.total))
                    Spacer()
                    metric("AI turns", store.data.codexDirectory == nil ? "—" : String(session.usage.turns))
                    Spacer()
                    metric("Reviewed", "\(store.reviewedCount)/\(store.totalChanges)")
                }
                Button { showDetails(.evidence) } label: {
                    HStack { Label("Why this color?", systemImage: "bubble.left.and.text.bubble.right"); Spacer(); Image(systemName: "chevron.right") }
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).controlSize(.regular)
                Button { showDetails(.review) } label: {
                    HStack { Label("Review changes", systemImage: "doc.text.magnifyingglass"); Spacer(); Image(systemName: "chevron.right") }
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).controlSize(.regular)
                Button {
                    store.requestCheck(); showDetails(.checks)
                } label: {
                    HStack {
                        Label(session.pendingCheck == nil ? "Thinking check" : "A quick check is ready", systemImage: "lightbulb")
                        Spacer(); Image(systemName: "arrow.up.right")
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).tint(session.pendingCheck == nil ? .secondary : .orange)
                if store.data.codexDirectory == nil {
                    Button("Connect Codex usage…", action: store.connectCodex).buttonStyle(.link).font(.system(size: 11))
                }
            } else {
                Button("Start a project session…", action: store.chooseProject)
                    .buttonStyle(.borderedProminent).frame(maxWidth: .infinity).disabled(!store.canWrite)
            }
            Divider()
            HStack {
                Button("History") { showDetails(.history) }
                Spacer()
                if store.session != nil {
                    Button(store.paused ? "Resume" : "Pause") { store.paused ? store.resume() : store.pause() }
                }
                Button("Settings") { showDetails(.settings) }
            }.font(.system(size: 11)).buttonStyle(.link)
        }.padding(16).frame(width: 284).fixedSize(horizontal: false, vertical: true).background(Color(nsColor: .windowBackgroundColor))
    }
    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 17, weight: .medium)).monospacedDigit()
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
    }
}
