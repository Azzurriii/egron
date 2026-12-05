import SwiftUI
import EgronCore

/// The map's context menu items that move "You". The point under the pointer is read when an item is chosen.
struct MapHomeMenu {
    let isPinned: Bool
    let pin: (GeoPoint) -> Void
    let removePin: () -> Void

    @ViewBuilder
    func items(at point: @escaping () -> GeoPoint?) -> some View {
        Button("Set My Location Here", systemImage: "mappin.and.ellipse") {
            if let p = point(), HomeLocation.isValid(p) { pin(p) }
        }
        if isPinned {
            Button("Remove My Pinned Location", systemImage: "mappin.slash") { removePin() }
        }
    }
}
