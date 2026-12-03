import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The pictures and checks for images in a message, part of `--snapshot`. Every image is drawn here, and the
/// clipboard read is a private pasteboard, never yours.
extension Snapshotter {
    static func images(to folder: URL, model: AppModel) async {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vision-images-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let board = NSPasteboard.withUniqueName()
        defer {
            attachments = []
            ImageIntakeView.pasteboard = .general
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: scratch)
        }
        func check(_ ok: Bool, _ label: String) { print("images: \(ok ? "ok" : "FAIL") \(label)") }

        let screenshot = drawnScreenshot(width: 3456, height: 2234, accent: .systemBlue)
        let second = drawnScreenshot(width: 900, height: 900, accent: .systemOrange)
        let third = drawnScreenshot(width: 800, height: 1400, accent: .systemGreen)
        var held = Attached()
        held.add([.data(screenshot), .data(second), .data(third)])
        let large = held.images.first
        check(held.images.count == 3 && held.problem == nil && large.map { max($0.image.width, $0.image.height) == Attachment.maxEdge && $0.data.count < 1024 * 1024 } == true,
              "a Retina screenshot is shrunk to \(large?.image.width ?? 0)×\(large?.image.height ?? 0), \((large?.data.count ?? 0) / 1024) KB")

        let noise = noiseImage(side: 2600)
        let heavy = try? Attachment.make(noise, name: "noise.png", fromFile: true)
        check(heavy.map { $0.mimeType == "image/jpeg" && $0.data.count <= Attachment.maxBytes } == true,
              "an image too big as a PNG goes as a JPEG under the limit (\((heavy?.data.count ?? 0) / 1024) KB)")

        let notes = scratch.appendingPathComponent("notes.pdf")
        try? Data("%PDF-1.4 not an image".utf8).write(to: notes)
        var refused = Attached()
        refused.add([.file(notes)])
        check(refused.images.isEmpty && refused.problem == "notes.pdf isn't a PNG, JPEG, GIF or WebP image.", "an unsupported file is refused in words")
        var full = Attached()
        full.add(Array(repeating: .data(second), count: Attachment.maxCount + 1))
        check(full.images.count == Attachment.maxCount && full.problem != nil, "a sixth image is refused in words")

        let shot = scratch.appendingPathComponent("shot.png")
        try? second.write(to: shot)
        func offered(pasting: Bool, _ fill: () -> Void) -> Int {
            board.clearContents()
            fill()
            return Attached.offers(on: board, pasting: pasting).count
        }
        check(offered(pasting: true) { board.setData(second, forType: .png) } == 1, "an image on the clipboard pastes")
        check(offered(pasting: true) { board.setString("let a = 1", forType: .string) } == 0, "text still pastes as text")
        check(offered(pasting: true) {
            board.setString("let a = 1", forType: .string)
            board.setData(second, forType: .png)
        } == 0, "text that comes with a picture of itself pastes as text")
        check(offered(pasting: false) { board.writeObjects([shot as NSURL]) } == 1, "a dropped image file is taken")
        check(offered(pasting: true) { board.writeObjects([notes as NSURL]) } == 0 && offered(pasting: false) { board.writeObjects([notes as NSURL]) } == 1,
              "another file pastes as before, and dropped is answered")

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            func window() -> (NSWindow, NSView) {
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                let host = NSHostingView(rootView: RootView().environment(model))
                window.contentView = host
                window.setContentSize(CGSize(width: 1200, height: 760))
                return (window, host.superview ?? host)
            }
            func picture(_ name: String, of view: NSView) async {
                try? await Task.sleep(for: .milliseconds(700))
                write(view, to: folder.appendingPathComponent("\(name)-\(suffix).png"))
            }

            // The message box with images waiting in it.
            model.route = .home
            attachments = held.images
            let (_, home) = window()
            await picture("images-composer", of: home)
            attachments = []

            // Sent: one with words, then several without.
            model.chat = [
                ChatMessage(role: .user, text: "Why is this dashboard red?", images: Array(held.images.prefix(1))),
                ChatMessage(role: .assistant, text: "The second panel is over its limit."),
                ChatMessage(role: .user, text: "", images: held.images),
            ]
            model.route = .chat
            let (_, chat) = window()
            await picture("images-chat", of: chat)
        }

        // Cmd+V, as the keyboard sends it, into the box being typed in.
        ImageIntakeView.pasteboard = board
        board.clearContents()
        board.setData(second, forType: .png)
        model.chat = []
        model.route = .home
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: RootView().environment(model))
        window.contentView = host
        try? await Task.sleep(for: .milliseconds(700))
        func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
            (view as? V) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        if let field = find(NSTextField.self, in: host), window.makeFirstResponder(field),
           let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9) {
            NSApp.sendEvent(key)
            try? await Task.sleep(for: .milliseconds(500))
            write(host, to: folder.appendingPathComponent("images-pasted.png"))
            print("images: look at images-pasted.png, which should hold one thumbnail")
        } else {
            check(false, "the message box could not be focused to try Cmd+V")
        }

        // The overlay that takes drops must let clicks through: press Send, where the pictures above show it.
        model.chat = []
        model.route = .home
        attachments = Array(held.images.prefix(1))
        // Clicks only reach a window that is on a screen's list, so this one is put there far outside every screen.
        let clicked = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 1200, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
        clicked.contentView = NSHostingView(rootView: RootView().environment(model))
        clicked.orderFrontRegardless()
        defer { clicked.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(900))
        attachments = []
        write(clicked.contentView!, to: folder.appendingPathComponent("images-click.png"))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            // From the window's bottom left corner, in points.
            if let click = NSEvent.mouseEvent(with: type, location: CGPoint(x: 731, y: 760 - 394), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: clicked.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(click, atStart: false)
            }
        }
        try? await Task.sleep(for: .milliseconds(1500))
        check(model.chat.first?.images.count == 1, "a click on Send goes through the drop overlay, and sends an image without words")

        // A task's box: your note goes into the flow with its images. With no connection the question itself fails.
        if let task = model.waiting.first ?? model.tasks.first {
            await model.open(task.id)
            if let current = model.current {
                await model.ask(about: current, "This is what staging shows.", images: Array(held.images.prefix(2)))
            }
            let noted = model.current?.flow?.last { $0.source == "you" }
            check(noted?.note == "2 images attached" && noted.map { model.taskImages[$0.id]?.count == 2 } == true, "a task's message keeps its images for this run")
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let suffix = appearance == .aqua ? "light" : "dark"
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 1100), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                let host = NSHostingView(rootView: RootView().environment(model))
                window.contentView = host
                window.setContentSize(CGSize(width: 1200, height: 1100))
                try? await Task.sleep(for: .milliseconds(900))
                write(host.superview ?? host, to: folder.appendingPathComponent("images-task-\(suffix).png"))
            }
        }

        // The images reach the core in the shape it reads: it names a wrong type, and gets past checking a right one.
        // The address is a closed port on this computer, so nothing answers.
        struct Answer: Decodable, Sendable { let text: String }
        struct Used: Decodable, Sendable { let model: String? }
        guard let core = model.core, let image = held.images.first else { return }
        let _: Used? = try? await core.call("connection.use", ["providerId": "local", "address": "http://127.0.0.1:9", "model": "nobody", "apiKey": "none"])
        func failure(_ images: [JSON]) async -> String {
            do {
                let _: Answer = try await core.call("chat.send", ["text": "", "images": .array(images)])
                return ""
            } catch {
                return error.localizedDescription
            }
        }
        let wrong = await failure([.object(["mimeType": "image/tiff", "data": .string(image.data.base64EncodedString())])])
        let right = await failure([image.param])
        check(wrong.hasPrefix("The image is image/tiff.") && right.hasPrefix("The model did not answer"), "the core reads the images the app sends")
        let _: Used? = try? await core.call("connection.clear")
    }

    /// Something that reads as a screenshot: a window, a title bar and a few bars.
    private static func drawnScreenshot(width: Int, height: Int, accent: NSColor) -> Data {
        png(width: width, height: height) { context in
            let w = CGFloat(width), h = CGFloat(height)
            context.setFillColor(CGColor(gray: 0.96, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.setFillColor(accent.cgColor)
            context.fill(CGRect(x: 0, y: h * 0.86, width: w, height: h * 0.14))
            for (row, length) in [0.8, 0.55, 0.7, 0.35].enumerated() {
                context.setFillColor(row == 1 ? accent.cgColor : CGColor(gray: 0.7, alpha: 1))
                context.fill(CGRect(x: w * 0.08, y: h * (0.66 - 0.16 * CGFloat(row)), width: w * 0.84 * length, height: h * 0.08))
            }
        }
    }

    private static func noiseImage(side: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        arc4random_buf(&bytes, bytes.count)
        let image = bytes.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    }

    private static func png(width: Int, height: Int, draw: (CGContext) -> Void) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(context)
        return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    }
}
