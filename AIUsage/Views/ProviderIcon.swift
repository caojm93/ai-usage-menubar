import AppKit
import SwiftUI

struct ProviderIcon: View {
    let provider: ProviderID
    var size: CGFloat = 16

    private struct CacheKey: Hashable {
        let provider: ProviderID
        let scaledSize: Int
    }

    @MainActor
    private static var templateCache: [CacheKey: NSImage] = [:]

    var body: some View {
        Image(nsImage: Self.templateImage(for: provider, size: size))
            .renderingMode(.template)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @MainActor
    static func templateImage(for provider: ProviderID, size: CGFloat) -> NSImage {
        let key = CacheKey(
            provider: provider,
            scaledSize: Int((size * 2).rounded())
        )
        if let cached = templateCache[key] {
            return cached
        }

        guard let source = NSImage(named: provider.iconAssetName),
              let image = source.copy() as? NSImage else {
            return NSImage(size: NSSize(width: size, height: size))
        }

        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        templateCache[key] = image
        return image
    }
}
