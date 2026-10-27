import FotonCore
import SwiftUI

/// Menu listing the spatial orders, grouped as stage directions, radial and viewer-based.
struct OrderMenu<Label: View>: View {
    let action: (FixtureOrder) -> Void
    @ViewBuilder var label: () -> Label

    private var groups: [[FixtureOrder]] { orderMenuGroups }

    var body: some View {
        Menu {
            Text("Izquierda/derecha vistas desde el público")
            ForEach(groups.indices, id: \.self) { i in
                if i > 0 { Divider() }
                if groups[i].first?.usesViewer == true {
                    Text("Según la cámara de la vista 3D")
                }
                ForEach(groups[i], id: \.self) { order in
                    Button(order.rawValue) { action(order) }
                }
            }
        } label: {
            label()
        }
    }
}

private let orderMenuGroups: [[FixtureOrder]] = [
    [.leftToRight, .rightToLeft, .backToFront, .frontToBack, .bottomToTop, .topToBottom],
    [.centerOut, .outsideIn, .clockwise, .counterClockwise],
    [.viewerLeftToRight, .viewerRightToLeft, .viewerTopToBottom],
    [.reversed],
]
