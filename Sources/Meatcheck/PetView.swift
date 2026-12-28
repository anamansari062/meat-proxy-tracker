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
    @Environment(\.colorScheme) private var scheme

    private var accentColor: Color {
        PetColors.juice(store.juiceLevel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.demoJuice != nil {
                PetDemoControls(store: store)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(accentColor.opacity(0.24))
                                .frame(width: 16, height: 16)
                            Circle()
                                .fill(accentColor)
                                .frame(width: 8, height: 8)
                        }
                        Text(store.juiceTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let session = store.session {
                            StatusPill(
                                text: session.projectName,
                                color: .secondary,
                                systemImage: store.data.followLatestProject ? "folder" : "pin.fill"
                            )
                        }
                    }
                    .accessibilityElement(children: .combine)

                    if store.juiceLevel != nil {
                        JuiceReserveBar(level: store.juiceLevel)
                            .padding(.top, 1)
                    }
                }

                if showsQuiz {
                    Divider().opacity(0.45)
                    QuizView(store: store, compact: true)
                    Button { store.quizExpanded = false } label: {
                        Label("Hide test", systemImage: "chevron.up")
                    }
                    .buttonStyle(MeatGhostButtonStyle())
                    .frame(maxWidth: .infinity)
                } else {
                    Text(store.petMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)

                    primaryAction
                }

                Divider().opacity(0.45)

                footerActions
            }
        }
        .padding(16)
        .frame(width: showsQuiz ? 440 : 288)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The test stays open after a pass so the "color is back" result is visible.
    private var showsQuiz: Bool {
        store.quizExpanded && store.demoJuice == nil && store.session != nil
            && (store.needsCodeCheck || store.quiz != nil || store.quizOutcome != nil || store.activeRecovery != nil)
    }

    /// One obvious next step for the current state.
    @ViewBuilder private var primaryAction: some View {
        if !store.canWrite {
            Button { showDetails(.settings) } label: {
                Label("Open Settings", systemImage: "gearshape")
            }
            .buttonStyle(MeatPrimaryButtonStyle(fullWidth: true))
        } else if store.session == nil {
            if !store.data.followLatestProject {
                Button { store.chooseProject() } label: {
                    Label("Choose project…", systemImage: "folder")
                }
                .buttonStyle(MeatPrimaryButtonStyle(fullWidth: true))
            }
        } else if !store.sourcesConnected {
            EmptyView()
        } else if store.paused {
            Button { store.resume() } label: {
                Label("Resume tracking", systemImage: "play.fill")
            }
            .buttonStyle(MeatPrimaryButtonStyle(tint: Color(red: 0.30, green: 0.68, blue: 0.40), fullWidth: true))
        } else if !store.conversationEnabled {
            Button { store.setConversationEnabled(true) } label: {
                Label("Enable chat coloring", systemImage: "sparkles")
            }
            .buttonStyle(MeatPrimaryButtonStyle(fullWidth: true))
        } else if store.needsCodeCheck {
            Button { store.quizExpanded = true } label: {
                Label("Get color back", systemImage: "bolt.fill")
            }
            .buttonStyle(MeatPrimaryButtonStyle(tint: Color(red: 0.28, green: 0.64, blue: 0.39), fullWidth: true))
        }
    }

    @ViewBuilder private var footerActions: some View {
        HStack(spacing: 4) {
            if store.session != nil && store.canWrite {
                if store.sourcesConnected && store.conversationEnabled && !store.paused {
                    Button { Task { await store.refreshColor() } } label: {
                        Label(store.analyzingConversation || store.refreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.analyzingConversation || store.refreshing)
                }
                if store.data.followLatestProject {
                    Button { store.chooseProject() } label: {
                        Label("Pin project", systemImage: "pin")
                    }
                } else {
                    Button { store.setFollowLatestProject(true) } label: {
                        Label("Follow latest", systemImage: "sparkles")
                    }
                }
            } else if store.session == nil {
                Button { store.showSetup() } label: {
                    Label("How it works", systemImage: "questionmark.circle")
                }
                if store.data.followLatestProject {
                    Button { store.chooseProject() } label: {
                        Label("Pick project", systemImage: "folder")
                    }
                }
            }
            Spacer(minLength: 0)
            Button { showDetails(.settings) } label: {
                Image(systemName: "gearshape")
            }
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .buttonStyle(MeatGhostButtonStyle())
    }
}

private struct PetDemoControls: View {
    @ObservedObject var store: AppStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Preview colors").font(.system(size: 14, weight: .semibold))
                Spacer()
                StatusPill(text: "Demo", color: .orange, systemImage: "eye")
            }
            Text("Scrub from full green through orange to low red. Real tracking stays untouched.")
                .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(PetPreview.allCases) { preview in
                    let selected = abs((store.demoJuice ?? -1) - preview.level) < 0.001
                    let swatch = PetColors.juice(preview.level)
                    Button { store.previewColor(preview) } label: {
                        VStack(spacing: 6) {
                            Circle()
                                .fill(swatch.gradient)
                                .frame(width: 22, height: 22)
                                .shadow(color: swatch.opacity(0.35), radius: 4, y: 1)
                            Text(preview.name).font(.system(size: 11, weight: selected ? .semibold : .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selected ? swatch.opacity(0.14) : Color.primary.opacity(scheme == .dark ? 0.05 : 0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(selected ? swatch.opacity(0.55) : Color.primary.opacity(0.07), lineWidth: selected ? 1.25 : 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Preview \(preview.name)")
                }
            }
            VStack(spacing: 6) {
                Slider(value: Binding(get: { store.demoJuice ?? 1 }, set: store.previewJuice), in: 0...1)
                    .tint(PetColors.juice(store.demoJuice))
                    .accessibilityLabel("Preview juice level")
                HStack {
                    Text("Empty · red")
                    Spacer()
                    Text("Full · green")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            }
            HStack {
                Text("Actual: \(store.juiceTitle)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Button { store.endPreview() } label: {
                Text("Exit preview")
            }
            .buttonStyle(MeatPrimaryButtonStyle(fullWidth: true))
        }
    }
}
