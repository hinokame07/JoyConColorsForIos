import XCTest
@testable import JoyConColorStudio

final class JoyCon2ProtocolTests: XCTestCase {
    func testReadCommandContainsAddressInLittleEndian() {
        let command = [UInt8](JoyCon2Protocol.readCommand(address: 0x13000))
        XCTAssertEqual(Array(command.prefix(12)), [2, 0x91, 1, 4, 0, 8, 0, 0, 0x40, 0x7E, 0, 0])
        XCTAssertEqual(Array(command.suffix(4)), [0x00, 0x30, 0x01, 0x00])
    }

    func testIdentifyFiveColorLeftJoyCon() throws {
        var bytes = [UInt8](repeating: 0, count: JoyCon2Protocol.factoryLength)
        let serial = Array("ABCD1234".utf8)
        bytes.replaceSubrange(2..<(2 + serial.count), with: serial)
        bytes[0x12] = 0x7E
        bytes[0x13] = 0x05
        bytes[0x14] = 0x67
        bytes[0x15] = 0x20
        bytes[0x18] = 0x05
        let rawColors: [UInt8] = [255, 0, 0, 0, 255, 0, 0, 0, 255, 1, 2, 3, 4, 5, 6]
        bytes.replaceSubrange(0x19..<(0x19 + rawColors.count), with: rawColors)

        let identity = try JoyCon2Protocol.identify(factoryArea: Data(bytes))
        XCTAssertEqual(identity.side, .left)
        XCTAssertEqual(identity.serial, "ABCD1234")
        XCTAssertEqual(identity.colors.count, 5)
        XCTAssertEqual(identity.colors[0], RGBColor(red: 255, green: 0, blue: 0))
    }

    func testWriteCommandUsesFactoryWriteOpcodeAndAddress() throws {
        let colors = [RGBColor(red: 1, green: 2, blue: 3), RGBColor(red: 4, green: 5, blue: 6)]
        let command = [UInt8](try JoyCon2Protocol.writeColorsCommand(profileType: 5, colors: colors))
        XCTAssertEqual(command[3], 0xFD)
        XCTAssertEqual(Array(command[12..<16]), [0x18, 0x30, 0x01, 0x00])
        XCTAssertEqual(Array(command[16...]), [5, 1, 2, 3, 4, 5, 6])
    }

    func testSameExceptColorsDetectsChangesOutsideColorBytes() throws {
        var original = [UInt8](repeating: 0, count: JoyCon2Protocol.factoryLength)
        let serial = Array("ABCD1234".utf8)
        original.replaceSubrange(2..<(2 + serial.count), with: serial)
        original[0x12] = 0x7E
        original[0x13] = 0x05
        original[0x14] = 0x67
        original[0x15] = 0x20
        original[0x18] = 5
        let changed = original
        let changedColors = try JoyCon2Protocol.replacingColors(
            in: Data(original),
            colors: (0..<5).map { RGBColor(red: UInt8($0), green: 10, blue: 20) }
        )
        XCTAssertTrue(JoyCon2Protocol.sameExceptColors(Data(original), changedColors, colorCount: 5))

        var unsafeChange = changed
        unsafeChange[0x100] = 1
        XCTAssertFalse(JoyCon2Protocol.sameExceptColors(Data(original), Data(unsafeChange), colorCount: 5))
    }
}
