import Foundation

enum JoyCon2ProtocolError: LocalizedError {
    case invalidFactoryArea
    case unsupportedController
    case malformedReadResponse
    case invalidColorCount
    case memoryChangedBeforeWrite
    case backupMismatch
    case memoryMismatch
    case writeRefused
    case writeUnverified

    var errorDescription: String? {
        switch self {
        case .invalidFactoryArea: return "A área de fábrica recebida está incompleta."
        case .unsupportedController: return "Este dispositivo não foi reconhecido como Joy-Con 2."
        case .malformedReadResponse: return "O controle enviou uma resposta SPI inválida."
        case .invalidColorCount: return "A quantidade de cores não corresponde ao perfil deste controle."
        case .memoryChangedBeforeWrite: return "A memória mudou antes do comando de gravação. Nada foi escrito."
        case .backupMismatch: return "Nenhum backup válido corresponde à memória atual deste controle. Faça um novo backup antes de gravar."
        case .memoryMismatch: return "A leitura após a gravação divergiu fora dos bytes de cor. Novas gravações foram bloqueadas."
        case .writeRefused: return "O controle recusou a alteração. Nenhuma mudança foi confirmada."
        case .writeUnverified: return "A resposta de gravação não foi confirmada pelo controle."
        }
    }
}

enum JoyCon2Protocol {
    static let memorySize = 0x20_0000
    static let blockSize = 0x40
    static let factoryStart = 0x1_3000
    static let factoryEnd = 0x1_5000
    static let typeOffset = 0x1_3018
    static let colorsOffset = 0x1_3019
    static let factoryLength = factoryEnd - factoryStart
    static let blocksPerBackup = memorySize / blockSize

    static let commandCharacteristicUUID = "649D4AC9-8EB7-4E6C-AF44-1EA54FE5F005"
    static let responseCharacteristicUUID = "C765A961-D9D8-4D36-A20A-5315B111836A"

    static let playerLightCommand = Data([
        0x09, 0x91, 0x01, 0x07, 0x00, 0x08, 0x00, 0x00,
        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    ])

    static func readCommand(address: Int) -> Data {
        precondition(address >= 0 && address + blockSize <= memorySize)
        var bytes: [UInt8] = [
            0x02, 0x91, 0x01, 0x04, 0x00, 0x08, 0x00, 0x00,
            UInt8(blockSize), 0x7E, 0x00, 0x00
        ]
        bytes.append(contentsOf: littleEndian32(address))
        return Data(bytes)
    }

    static func writeColorsCommand(profileType: UInt8, colors: [RGBColor]) throws -> Data {
        guard (1...9).contains(colors.count) else {
            throw JoyCon2ProtocolError.invalidColorCount
        }
        var payload: [UInt8] = [profileType]
        for color in colors { payload.append(contentsOf: color.bytes) }

        var bytes: [UInt8] = [
            0x02, 0x91, 0x01, 0xFD, 0x00,
            UInt8(8 + payload.count), 0x00, 0x00,
            UInt8(payload.count), 0x7E, 0x00, 0x00
        ]
        bytes.append(contentsOf: littleEndian32(typeOffset))
        bytes.append(contentsOf: payload)
        return Data(bytes)
    }

    static func parseReadResponse(_ packet: Data, address: Int) -> Data? {
        guard packet.count >= 16 + blockSize else { return nil }
        let bytes = [UInt8](packet)
        guard bytes[0] == 0x02,
              bytes[1] == 0x01,
              bytes[3] == 0x04,
              Int(bytes[8]) == blockSize,
              Array(bytes[12..<16]) == littleEndian32(address) else { return nil }
        return Data(bytes[16..<(16 + blockSize)])
    }

    static func identify(factoryArea: Data) throws -> ControllerIdentity {
        guard factoryArea.count == factoryLength else {
            throw JoyCon2ProtocolError.invalidFactoryArea
        }
        let bytes = [UInt8](factoryArea)
        let serialBytes = Array(bytes[2..<0x12])
        let serialEnd = serialBytes.lastIndex(where: { $0 != 0 && $0 != 0xFF }).map { $0 + 1 } ?? 0
        let serial = String(bytes: serialBytes[..<serialEnd], encoding: .ascii) ?? ""
        let vendor = littleEndian16(bytes, 0x12)
        let product = littleEndian16(bytes, 0x14)

        guard vendor == 0x057E,
              let side = JoyConSide.allCases.first(where: { $0.productID == product }),
              (8...16).contains(serial.count),
              serial.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else {
            throw JoyCon2ProtocolError.unsupportedController
        }

        let profileType = bytes[typeOffset - factoryStart]
        let colorCount: Int
        switch profileType {
        case 0x00, 0x01, 0xFF:
            colorCount = 0
        case 0x02...0x04:
            colorCount = 4
        default:
            colorCount = 5
        }

        let start = colorsOffset - factoryStart
        let colors = (0..<colorCount).map { index -> RGBColor in
            let offset = start + index * 3
            return RGBColor(red: bytes[offset], green: bytes[offset + 1], blue: bytes[offset + 2])
        }

        return ControllerIdentity(side: side, serial: serial, profileType: profileType, colors: colors)
    }

    static func sameExceptColors(_ lhs: Data, _ rhs: Data, colorCount: Int) -> Bool {
        guard lhs.count == factoryLength,
              rhs.count == factoryLength,
              (0...9).contains(colorCount) else { return false }
        let start = colorsOffset - factoryStart
        let end = start + colorCount * 3
        return lhs.prefix(start) == rhs.prefix(start)
            && lhs.suffix(factoryLength - end) == rhs.suffix(factoryLength - end)
    }

    static func replacingColors(in factoryArea: Data, colors: [RGBColor]) throws -> Data {
        let identity = try identify(factoryArea: factoryArea)
        guard !identity.colors.isEmpty, identity.colors.count == colors.count else {
            throw JoyCon2ProtocolError.invalidColorCount
        }
        var updated = factoryArea
        let start = colorsOffset - factoryStart
        var bytes: [UInt8] = []
        for color in colors { bytes.append(contentsOf: color.bytes) }
        updated.replaceSubrange(start..<(start + bytes.count), with: bytes)
        return updated
    }

    static func backupFactoryArea(from fullBackup: Data) throws -> Data {
        guard fullBackup.count == memorySize else { throw JoyCon2ProtocolError.invalidFactoryArea }
        let start = factoryStart
        return fullBackup.subdata(in: start..<factoryEnd)
    }

    static func backupColors(from fullBackup: Data) throws -> [RGBColor] {
        try identify(factoryArea: backupFactoryArea(from: fullBackup)).colors
    }

    static func littleEndian16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func littleEndian32(_ value: Int) -> [UInt8] {
        let value = UInt32(value)
        return [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
    }
}
