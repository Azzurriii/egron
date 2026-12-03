import SwiftUI
import AppKit

/// Country flags from `Flags/flags.json`: flag-icons drawn to PNG by `scripts/render-flags.swift`.
/// The file is read on the first lookup, and each flag is decoded once.
@MainActor
public final class CountryFlagLibrary {
    public static let empty = CountryFlagLibrary(url: nil)

    private let url: URL?
    private var encoded: [String: String]?
    private var images: [String: Flag] = [:]

    struct Flag {
        let image: NSImage
        /// False for a flag that is not a rectangle (Nepal), which is drawn without rounded corners or an edge.
        let isRectangular: Bool
    }

    public init(url: URL?) { self.url = url }

    /// The flag for an ISO 3166 alpha-2 code, any case. Other codes ("LAN", "??") have none.
    public func image(for code: String) -> NSImage? { flag(for: code)?.image }

    func flag(for code: String) -> Flag? {
        guard let key = Self.key(for: code) else { return nil }
        if let flag = images[key] { return flag }
        guard let base64 = table()[key], let data = Data(base64Encoded: base64),
              let rep = NSBitmapImageRep(data: data) else { return nil }
        let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
        image.addRepresentation(rep)
        let corner = rep.colorAt(x: rep.pixelsWide - 1, y: rep.pixelsHigh - 1)?.alphaComponent ?? 1
        let flag = Flag(image: image, isRectangular: corner > 0.5)
        images[key] = flag
        return flag
    }

    nonisolated static func key(for code: String) -> String? {
        let scalars = code.unicodeScalars
        guard scalars.count == 2, scalars.allSatisfy({ ("A"..."Z").contains($0) || ("a"..."z").contains($0) }) else { return nil }
        return code.lowercased()
    }

    private func table() -> [String: String] {
        if let encoded { return encoded }
        struct File: Decodable { var flags: [String: String] }
        let flags = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.flags ?? [:]
        encoded = flags
        return flags
    }
}

/// A flat 4:3 flag with softly rounded corners and a hairline edge, or nothing when there is no flag for the code.
struct CountryFlagImage: View {
    @Environment(AppModel.self) private var model
    let code: String
    var width: CGFloat = 20

    var body: some View {
        if let flag = model.countryFlags.flag(for: code) {
            let shape = RoundedRectangle(cornerRadius: flag.isRectangular ? max(2, width * 0.12) : 0, style: .continuous)
            Image(nsImage: flag.image)
                .resizable()
                .interpolation(.high)
                .frame(width: width, height: width * 0.75)
                .clipShape(shape)
                .overlay(shape.strokeBorder(.primary.opacity(flag.isRectangular ? 0.12 : 0), lineWidth: 0.5))
                .accessibilityHidden(true)
        }
    }

    static func exists(_ code: String, in model: AppModel) -> Bool { model.countryFlags.image(for: code) != nil }
}
