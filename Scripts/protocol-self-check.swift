import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

@main
struct ProtocolSelfCheck {
    static func main() throws {

    var bytes = [UInt8](repeating: 0, count: JoyCon2Protocol.factoryLength)
    let serial = Array("ABCD1234".utf8)
    bytes.replaceSubrange(2..<(2 + serial.count), with: serial)
    bytes[0x12] = 0x7E
    bytes[0x13] = 0x05
    bytes[0x14] = 0x67
    bytes[0x15] = 0x20
    bytes[0x18] = 0x05
    let colors: [UInt8] = [255, 0, 0, 0, 255, 0, 0, 0, 255, 1, 2, 3, 4, 5, 6]
    bytes.replaceSubrange(0x19..<(0x19 + colors.count), with: colors)
    let factory = Data(bytes)
    let identity = try JoyCon2Protocol.identify(factoryArea: factory)
    expect(identity.side == .left, "left controller PID")
    expect(identity.serial == "ABCD1234", "serial parse")
    expect(identity.colors.count == 5, "five color slots")

    let read = [UInt8](JoyCon2Protocol.readCommand(address: 0x13000))
    expect(Array(read.suffix(4)) == [0x00, 0x30, 0x01, 0x00], "SPI address little endian")

    let newColors = (0..<5).map { RGBColor(red: UInt8($0), green: 10, blue: 20) }
    let updated = try JoyCon2Protocol.replacingColors(in: factory, colors: newColors)
    expect(JoyCon2Protocol.sameExceptColors(factory, updated, colorCount: 5), "only color bytes changed")

    let write = [UInt8](try JoyCon2Protocol.writeColorsCommand(profileType: 5, colors: newColors))
    expect(write[3] == 0xFD, "factory write opcode")
    expect(Array(write[12..<16]) == [0x18, 0x30, 0x01, 0x00], "factory profile address")

    var response = [UInt8](repeating: 0, count: 16 + JoyCon2Protocol.blockSize)
    response[0] = 0x02
    response[1] = 0x01
    response[3] = 0x04
    response[8] = 0x40
    response.replaceSubrange(12..<16, with: JoyCon2Protocol.littleEndian32(0x13000))
    response.replaceSubrange(16..<16 + JoyCon2Protocol.blockSize, with: [UInt8](repeating: 0xAB, count: JoyCon2Protocol.blockSize))
    expect(JoyCon2Protocol.parseReadResponse(Data(response), address: 0x13000)?.count == 64, "SPI response parser")

    print("OK: protocolo Joy-Con 2, identificação, leitura, comando de cor e comparação segura.")
    }
}
