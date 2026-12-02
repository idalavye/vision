import AppKit
import SwiftUI

/// A borderless panel pinned to the top centre of the main screen, over the notch. Its transparent area passes clicks
/// through, so only the black shape is interactive.
final class NotchPanel: NSPanel {
    static let size = CGSize(width: 560, height: 320)

    init(model: AppModel) {
        super.init(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        isMovable = false
        contentView = NSHostingView(rootView: NotchView().environment(model))
        reposition()
        NotificationCenter.default.addObserver(self, selector: #selector(reposition), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    override var canBecomeKey: Bool { false }

    @objc private func reposition() {
        guard let screen = NSScreen.main else { return }
        setFrame(CGRect(x: screen.frame.midX - Self.size.width / 2, y: screen.frame.maxY - Self.size.height, width: Self.size.width, height: Self.size.height), display: true)
    }
}

/// Idle it is a pill with the mark and the waiting count. Clicked, it opens to the first waiting task.
struct NotchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var open: Bool
    @State private var index = 0

    init(startOpen: Bool = false) { _open = State(initialValue: startOpen) }

    private var task: VTask? {
        let waiting = model.waiting
        return waiting.isEmpty ? nil : waiting[index % waiting.count]
    }

    private func show(_ id: String) {
        open = false
        NSApp.activate(ignoringOtherApps: true)
        if NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) == nil { openWindow(id: "main") }
        Task { await model.open(id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    index = 0
                    open.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Mark(size: 16)
                        if open { Text("vision").font(.system(size: 13, weight: .bold)).foregroundStyle(P.primary) }
                        Spacer()
                        Circle().fill(P.primary).frame(width: 6, height: 6)
                        Text("\(model.waiting.count)").font(.system(size: 12, weight: .semibold))
                    }
                    .frame(height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Vision: \(model.waiting.count) waiting on you")

                if open {
                    Text(model.headline).font(.system(size: 15, weight: .semibold))
                    if let task {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                IDChip(text: task.id)
                                Text(task.title).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(1)
                            }
                            Text(task.last.isEmpty ? "No events yet." : task.last).font(.system(size: 14)).lineLimit(2)
                            HStack(spacing: 6) {
                                Button("Open task") { show(task.id) }.buttonStyle(ActionButtonStyle(primary: true))
                                if model.waiting.count > 1 {
                                    Button("Next") { index += 1 }.buttonStyle(QuietButtonStyle())
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.base))
                        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
                    } else {
                        Text("You are clear. This opens when something needs you.").font(.vMeta).foregroundStyle(P.textSecondary)
                    }
                }
            }
            .padding(.horizontal, open ? 16 : 14)
            .padding(.bottom, open ? 14 : 0)
            .frame(width: open ? 500 : 260)
            .foregroundStyle(P.text)
            .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: open ? 24 : 12, bottomTrailingRadius: open ? 24 : 12))
            .animation(.spring(duration: 0.4, bounce: 0.18), value: open)
            // The notch is always black, so it always uses the dark palette.
            .environment(\.colorScheme, .dark)
            Spacer(minLength: 0)
        }
        .frame(width: NotchPanel.size.width, height: NotchPanel.size.height, alignment: .top)
    }
}
