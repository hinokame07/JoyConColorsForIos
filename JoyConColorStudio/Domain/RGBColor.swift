struct RGBColor: Codable, Equatable, Hashable, Identifiable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8

    var id: String { hex }
    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }

    init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }


    var bytes: [UInt8] { [red, green, blue] }

    static let defaults: [RGBColor] = [
        RGBColor(red: 0x28, green: 0x76, blue: 0xD2),
        RGBColor(red: 0xF3, green: 0xF5, blue: 0xF8),
        RGBColor(red: 0x4A, green: 0x9B, blue: 0xD8),
        RGBColor(red: 0x1D, green: 0x42, blue: 0x78),
        RGBColor(red: 0xF3, green: 0xF5, blue: 0xF8)
    ]
}
