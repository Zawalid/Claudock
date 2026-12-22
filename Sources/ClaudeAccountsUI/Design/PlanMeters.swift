import SwiftUI

/// The thin bar of one limit window: the account's colour until the window is nearly used up, then amber, then red.
struct PlanBar: View {
    var percent: Int?
    var tint: Color
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Tone.tile)
                if let percent, percent > 0 {
                    Capsule().fill(percent >= 100 ? Tone.danger : percent >= 80 ? Tone.warn : tint)
                        .frame(width: max(height, geometry.size.width * CGFloat(min(percent, 100)) / 100))
                }
            }
        }
        .frame(height: height)
    }
}
