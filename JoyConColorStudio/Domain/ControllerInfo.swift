import Foundation

enum JoyConSide: String, Codable, CaseIterable {
    case left
    case right

    var title: String { self == .left ? "Joy-Con 2 esquerdo" : "Joy-Con 2 direito" }
    var shortTitle: String { self == .left ? "L" : "R" }
    var productID: UInt16 { self == .left ? 0x2067 : 0x2066 }
}

struct ControllerIdentity: Equatable, Codable {
    let side: JoyConSide
    let serial: String
    let profileType: UInt8
    let colors: [RGBColor]

    var maskedSerial: String {
        guard serial.count > 4 else { return "••••" }
        return "••••" + serial.suffix(4)
    }

    var colorLabels: [String] {
        if colors.count == 4 {
            return ["Corpo", "Botões", "Acento", "Analógico"]
        }
        return ["Corpo", "Botões", "Aro do analógico", "Analógico", "Trilho"]
    }
}
