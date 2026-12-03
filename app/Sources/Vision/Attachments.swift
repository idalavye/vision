import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// An image on its way to the assistant, already shrunk and encoded as it will be sent. It lives only in memory.
struct Attachment: Identifiable, Hashable, Sendable {
    let id = UUID()
    let name: String
    /// `image/png` or `image/jpeg`.
    let mimeType: String
    let data: Data
    let image: CGImage

    /// One entry of `chat.send`'s `images`.
    var param: JSON { .object(["mimeType": .string(mimeType), "data": .string(data.base64EncodedString())]) }

    static func == (a: Attachment, b: Attachment) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// The core's limits (see "Images in chat" in docs/kernel.md).
    static let maxCount = 5
    static let maxBytes = 3 * 1024 * 1024
    /// A bigger source is not even decoded.
    static let maxSourceBytes = 40 * 1024 * 1024
    /// A Retina screenshot comes down to this on its longer side, which keeps its text readable.
    static let maxEdge = 2000
    /// Above this a PNG is sent as a JPEG instead.
    private static let comfortableBytes = 1024 * 1024

    static let fileTypes: [UTType] = [.png, .jpeg, .gif, .webP]

    struct Refusal: LocalizedError {
        let sentence: String
        var errorDescription: String? { sentence }
    }

    /// Reads an image, turns it upright, shrinks it and encodes it again, which also drops its metadata (a photo's
    /// location). A file must be PNG, JPEG, GIF or WebP; the clipboard may also hand over a TIFF. Of an animation only
    /// the first frame is kept.
    static func make(_ data: Data, name: String, fromFile: Bool) throws -> Attachment {
        let refused = Refusal(sentence: "\(name) isn't a PNG, JPEG, GIF or WebP image.")
        guard data.count <= maxSourceBytes else { throw Refusal(sentence: "\(name) is too large. The limit is 40 MB.") }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?, let type = UTType(identifier),
              fileTypes.contains(type) || (!fromFile && type == .tiff),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw refused }

        var edge = min(maxEdge, max(width, height))
        while edge > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw refused }
            if type != .jpeg, let png = encode(image, as: .png), png.count <= comfortableBytes {
                return Attachment(name: name, mimeType: "image/png", data: png, image: image)
            }
            if let jpeg = encode(flattened(image), as: .jpeg), jpeg.count <= maxBytes {
                return Attachment(name: name, mimeType: "image/jpeg", data: jpeg, image: image)
            }
            edge = edge * 3 / 4
        }
        throw Refusal(sentence: "\(name) could not be made small enough to send.")
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// On white, because JPEG has no transparency and would show it as black.
    private static func flattened(_ image: CGImage) -> CGImage {
        let size = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return image }
        context.setFillColor(.white)
        context.fill(size)
        context.draw(image, in: size)
        return context.makeImage() ?? image
    }
}

/// What the message box holds besides its words, and why the last thing offered to it was not taken.
struct Attached {
    var images: [Attachment] = []
    var problem: String?

    /// Where an offered image comes from.
    enum Offer {
        case file(URL)
        case data(Data)
    }

    @MainActor mutating func add(_ offers: [Offer]) {
        problem = nil
        for offer in offers {
            guard images.count < Attachment.maxCount else {
                problem = "Vision can send at most \(Attachment.maxCount) images with one message."
                return
            }
            do {
                switch offer {
                case .file(let url):
                    let name = url.lastPathComponent
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    guard size <= Attachment.maxSourceBytes else { throw Attachment.Refusal(sentence: "\(name) is too large. The limit is 40 MB.") }
                    images.append(try Attachment.make(Data(contentsOf: url), name: name, fromFile: true))
                case .data(let data):
                    images.append(try Attachment.make(data, name: "Pasted image", fromFile: false))
                }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private static let imageData: [NSPasteboard.PasteboardType] = [
        .png, .init(UTType.jpeg.identifier), .init(UTType.gif.identifier), .init(UTType.webP.identifier), .tiff,
    ]
    static var dragTypes: [NSPasteboard.PasteboardType] { [.fileURL] + imageData }

    /// The images a pasteboard offers. A drop takes every file, so that a wrong one is refused in words. A paste takes
    /// them only when there is an image among them, and gives way to ordinary text, so that Cmd+V keeps pasting text.
    static func offers(on pasteboard: NSPasteboard, pasting: Bool) -> [Offer] {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty {
            let isImage = { (url: URL) in UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true }
            return pasting && !urls.contains(where: isImage) ? [] : urls.map(Offer.file)
        }
        // "Copy image" in a browser may bring the image's address along as text; other text wins over a picture of it.
        if pasting, let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
           !(text.hasPrefix("http") && !text.contains(where: \.isWhitespace)) {
            return []
        }
        for type in imageData {
            if let data = pasteboard.data(forType: type) { return [.data(data)] }
        }
        return []
    }
}

/// The paperclip: picks image files.
struct AttachButton: View {
    @SwiftUI.Binding var attached: Attached
    var size: CGFloat

    var body: some View {
        Button {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = Attachment.fileTypes
            panel.allowsMultipleSelection = true
            panel.prompt = "Attach"
            panel.message = "Choose images to send with your message."
            let done: (NSApplication.ModalResponse) -> Void = { response in
                if response == .OK { attached.add(panel.urls.map(Attached.Offer.file)) }
            }
            if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(P.textSecondary)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Attach images")
        .help("Attach images. You can also drop or paste them.")
    }
}

/// The thumbnails waiting in the box, each with its own way out.
struct AttachmentStrip: View {
    @SwiftUI.Binding var attached: Attached

    var body: some View {
        HStack(spacing: 10) {
            ForEach(attached.images) { attachment in
                Thumbnail(attachment: attachment, size: CGSize(width: 64, height: 48))
                    .overlay(alignment: .topTrailing) {
                        Button {
                            attached.images.removeAll { $0.id == attachment.id }
                            attached.problem = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(P.bg)
                                .frame(width: 17, height: 17)
                                .background(P.text, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(attachment.name)")
                        .help("Remove")
                        .offset(x: 6, y: -6)
                    }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }
}

/// The images of a message already sent: one at a readable size, several as a row of tiles.
struct SentImages: View {
    let images: [Attachment]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(images) { attachment in
                Thumbnail(attachment: attachment, size: images.count == 1 ? fitted(attachment.image) : CGSize(width: 116, height: 87))
            }
        }
    }

    private func fitted(_ image: CGImage) -> CGSize {
        let scale = min(320 / CGFloat(image.width), 220 / CGFloat(image.height), 1)
        return CGSize(width: max(40, CGFloat(image.width) * scale), height: max(30, CGFloat(image.height) * scale))
    }
}

private struct Thumbnail: View {
    let attachment: Attachment
    let size: CGSize

    var body: some View {
        Image(decorative: attachment.image, scale: 1)
            .resizable()
            .scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: P.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.md).strokeBorder(P.border))
            .accessibilityElement()
            .accessibilityLabel(attachment.name)
            .accessibilityAddTraits(.isImage)
    }
}

/// Lies over the message box to take dropped and pasted images. It is AppKit because the text field's editor would
/// otherwise take a dropped file as its path, and takes Cmd+V before SwiftUI hears of it. Clicks pass through it.
struct ImageIntake: NSViewRepresentable {
    @SwiftUI.Binding var attached: Attached
    @SwiftUI.Binding var targeted: Bool

    func makeNSView(context: Context) -> ImageIntakeView { ImageIntakeView() }

    func updateNSView(_ view: ImageIntakeView, context: Context) {
        view.take = { attached.add($0) }
        view.target = { targeted = $0 }
    }
}

final class ImageIntakeView: NSView {
    /// Where Cmd+V reads from. A snapshot run points it elsewhere, so that it never reads your clipboard.
    static var pasteboard = NSPasteboard.general

    var take: ([Attached.Offer]) -> Void = { _ in }
    var target: (Bool) -> Void = { _ in }
    private var monitor: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(Attached.dragTypes)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let isPaste = event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command && event.charactersIgnoringModifiers?.lowercased() == "v"
            let number = event.windowNumber
            let taken = isPaste && MainActor.assumeIsolated { self?.paste(inWindow: number) == true }
            return taken ? nil : event
        }
    }

    /// Takes the clipboard's images when the text being typed into is this box's own.
    func paste(inWindow number: Int) -> Bool {
        guard let window, window.windowNumber == number, let editor = window.firstResponder as? NSTextView,
              convert(bounds, to: nil).intersects(editor.convert(editor.visibleRect, to: nil)) else { return false }
        let offers = Attached.offers(on: Self.pasteboard, pasting: true)
        guard !offers.isEmpty else { return false }
        take(offers)
        return true
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !Attached.offers(on: sender.draggingPasteboard, pasting: false).isEmpty else { return [] }
        target(true)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { target(false) }
    override func draggingEnded(_ sender: any NSDraggingInfo) { target(false) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        target(false)
        let offers = Attached.offers(on: sender.draggingPasteboard, pasting: false)
        take(offers)
        return !offers.isEmpty
    }
}
