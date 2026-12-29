import SwiftUI
import UIKit

extension RGBColor {
    var swiftUIColor: Color {
        Color(.sRGB,
              red: Double(red) / 255,
              green: Double(green) / 255,
              blue: Double(blue) / 255,
              opacity: 1)
    }

    init(_ color: Color) {
        let uiColor = UIColor(color)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        self.init(
            red: UInt8((min(max(red, 0), 1) * 255).rounded()),
            green: UInt8((min(max(green, 0), 1) * 255).rounded()),
            blue: UInt8((min(max(blue, 0), 1) * 255).rounded())
        )
    }
}
