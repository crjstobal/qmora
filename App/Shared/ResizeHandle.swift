import AppKit
import SwiftUI

/// A horizontal divider you drag to resize the panel below it (an output console, say).
/// Dragging up makes the panel taller. The height lives in the caller, usually @AppStorage,
/// so each panel keeps the size the user gave it.
struct ResizeHandle: View {
    @Binding var height: Double
    var range: ClosedRange<Double> = 60...600
    @State private var startHeight: Double?
    @State private var isHovering = false

    var body: some View {
        Divider()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .contentShape(.rect)
            .onHover { inside in
                guard inside != isHovering else { return }
                isHovering = inside
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = startHeight ?? height
                        startHeight = start
                        height = min(max(start - drag.translation.height, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in startHeight = nil }
            )
            .padding(.vertical, -3)
            .help("Drag to resize")
            // Removed while the pointer is on it: put the cursor back, or it stays a resize arrow.
            .onDisappear {
                if isHovering { NSCursor.pop(); isHovering = false }
            }
    }
}
