import AppKit
import SwiftUI
import MeatcheckCore

/// A single continuous scale: green -> orange -> red as the reserve drains.
enum PetColors {
    static func juice(_ level: Double?) -> Color {
        guard let level, level.isFinite else { return Color(nsColor: .tertiaryLabelColor) }
        let value = min(1, max(0, level))
        let green = (0.40, 0.78, 0.49), orange = (0.98, 0.62, 0.22), red = (0.92, 0.28, 0.25)
        let start = value >= 0.5 ? orange : red
        let end = value >= 0.5 ? green : orange
        let t = value >= 0.5 ? (value - 0.5) * 2 : value * 2
        return Color(red: start.0 + (end.0 - start.0) * t, green: start.1 + (end.1 - start.1) * t, blue: start.2 + (end.2 - start.2) * t)
    }
}

/// Native input keeps a drag distinct from a click without making the editor active.
private struct PetInput: NSViewRepresentable {
    var label: String
    var click: () -> Void
    var menu: () -> NSMenu

    final class InputView: NSView {
        var click: () -> Void = {}
        var menuProvider: () -> NSMenu = { NSMenu() }
        private var downPoint = NSPoint.zero
        private var downOrigin = NSPoint.zero
        private var dragging = false

        override var isOpaque: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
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
        view.setAccessibilityHelp("Click for your current color and Get color back. Drag to move. Right-click for setup and settings.")
        return view
    }
    func updateNSView(_ view: InputView, context: Context) {
        view.click = click; view.menuProvider = menu
        view.setAccessibilityLabel(label)
    }
}

struct PetView: View {
    @ObservedObject var store: AppStore
    let toggleSummary: () -> Void
    let contextMenu: () -> NSMenu
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        BuddyFace(mood: store.petMood, juiceLevel: store.petJuiceLevel)
            .animation(reduceMotion ? nil : .easeInOut(duration: 2.8), value: store.petJuiceLevel)
            .shadow(color: .black.opacity(0.17), radius: 2, y: 2)
            .offset(y: breathing && !reduceMotion ? -2 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 2.5).repeatForever(autoreverses: true), value: breathing)
            .frame(width: 90, height: 84)
            .overlay {
                PetInput(label: "Meatcheck pet. \(store.petMessage)", click: toggleSummary, menu: contextMenu)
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
        VStack(alignment: .leading, spacing: 12) {
            if store.demoJuice != nil {
                PetDemoControls(store: store)
            } else {
                if let session = store.session {
                    HStack(spacing: 7) {
                        Circle().fill(PetColors.juice(store.juiceLevel)).frame(width: 10, height: 10)
                        Text(store.juiceTitle).font(.system(size: 13, weight: .semibold))
                        Spacer(minLength: 4)
                        Text(session.projectName).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }.accessibilityElement(children: .combine)
                }
                Text(store.petMessage)
                    .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                primaryAction
                if store.session != nil && store.canWrite {
                    HStack(spacing: 12) {
                        if store.sourcesConnected && store.conversationEnabled && !store.paused {
                            Button(store.analyzingConversation || store.refreshing ? "Refreshing…" : "Refresh color") { Task { await store.refreshColor() } }
                                .disabled(store.analyzingConversation || store.refreshing)
                        }
                        Button("Change project", action: store.chooseProject)
                    }.buttonStyle(.link).font(.system(size: 11))
                } else if store.session == nil {
                    Button("How it works", action: store.showSetup).buttonStyle(.link).font(.system(size: 11))
                }
            }
        }.padding(14).frame(width: 242).fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
    }

    /// One obvious next step for the current state.
    @ViewBuilder private var primaryAction: some View {
        if !store.canWrite {
            Button("Open Settings") { showDetails(.settings) }.buttonStyle(.borderedProminent)
        } else if store.session == nil {
            Button("Choose project…", action: store.chooseProject).buttonStyle(.borderedProminent)
        } else if !store.sourcesConnected {
            Button(store.selectedAgents == [.codex] ? "Connect Codex" : "Connect agents", action: store.connectAgents).buttonStyle(.borderedProminent)
        } else if store.paused {
            Button("Resume", action: store.resume).buttonStyle(.borderedProminent)
        } else if !store.conversationEnabled {
            Button("Enable chat coloring") { store.setConversationEnabled(true) }.buttonStyle(.borderedProminent)
        } else if store.needsCodeCheck {
            Button("Get color back") { showDetails(.quiz) }.buttonStyle(.borderedProminent).tint(.primary)
        }
    }
}


private struct PetDemoControls: View {
    @ObservedObject var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Juice demo").font(.system(size: 18, weight: .semibold))
                Spacer()
                Text("PREVIEW").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            Text("Slide from full green through orange to empty red. Tracking keeps its current state.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(PetPreview.allCases) { preview in
                    Button { store.previewColor(preview) } label: {
                        VStack(spacing: 5) {
                            Circle().fill(PetColors.juice(preview.level)).frame(width: 22, height: 22)
                            Text(preview.name).font(.system(size: 11))
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(Color.primary.opacity(abs((store.demoJuice ?? -1) - preview.level) < 0.001 ? 0.12 : 0.03), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityLabel("Preview \(preview.name)")
                }
            }
            Slider(value: Binding(get: { store.demoJuice ?? 1 }, set: store.previewJuice), in: 0...1)
                .accessibilityLabel("Preview juice level")
            HStack { Text("Empty · red"); Spacer(); Text("Full · green") }.font(.system(size: 10)).foregroundStyle(.secondary)
            Text("Actual: \(store.juiceTitle)").font(.system(size: 11)).foregroundStyle(.secondary)
            Button("Exit demo") { store.endPreview() }.buttonStyle(.borderedProminent)
        }
    }
}
