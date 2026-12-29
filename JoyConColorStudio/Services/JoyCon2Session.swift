import Foundation

@MainActor
final class JoyCon2Session {
    private let bluetooth: JoyConBluetoothManager
    private var lastPlayerLight = Date.distantPast

    init(bluetooth: JoyConBluetoothManager) {
        self.bluetooth = bluetooth
    }

    func readBlock(at address: Int) async throws -> Data {
        try await keepPlayerLightOn()
        var lastError: Error = BluetoothManagerError.responseTimeout
        for _ in 0..<5 {
            do {
                let packet = try await bluetooth.request(
                    JoyCon2Protocol.readCommand(address: address),
                    timeout: 1.5,
                    matching: { JoyCon2Protocol.parseReadResponse($0, address: address) != nil }
                )
                guard let payload = JoyCon2Protocol.parseReadResponse(packet, address: address) else {
                    throw JoyCon2ProtocolError.malformedReadResponse
                }
                return payload
            } catch {
                lastError = error
                try Task.checkCancellation()
            }
        }
        throw lastError
    }

    func readFactoryArea() async throws -> Data {
        var result = Data(capacity: JoyCon2Protocol.factoryLength)
        for address in stride(from: JoyCon2Protocol.factoryStart, to: JoyCon2Protocol.factoryEnd, by: JoyCon2Protocol.blockSize) {
            try Task.checkCancellation()
            result.append(try await readBlock(at: address))
        }
        return result
    }

    func writeColors(currentFactoryArea: Data, identity: ControllerIdentity, colors: [RGBColor]) async throws -> Data {
        let latest = try await readFactoryArea()
        let currentIdentity = try JoyCon2Protocol.identify(factoryArea: latest)
        guard currentIdentity.serial == identity.serial,
              currentIdentity.side == identity.side,
              currentIdentity.colors.count == colors.count,
              !colors.isEmpty else {
            throw JoyCon2ProtocolError.invalidColorCount
        }

        guard JoyCon2Protocol.sameExceptColors(currentFactoryArea, latest, colorCount: currentIdentity.colors.count) else {
            throw JoyCon2ProtocolError.memoryChangedBeforeWrite
        }

        let expected = try JoyCon2Protocol.replacingColors(in: latest, colors: colors)
        let command = try JoyCon2Protocol.writeColorsCommand(profileType: currentIdentity.profileType, colors: colors)
        try await sendPlayerLight()

        let acknowledgement = try await bluetooth.request(
            command,
            timeout: 5,
            matching: { packet in packet.count >= 4 && packet[0] == 0x02 && packet[3] == 0xFD }
        )

        let after = try await readFactoryArea()
        guard after == expected else {
            if after == latest { throw JoyCon2ProtocolError.writeRefused }
            throw JoyCon2ProtocolError.memoryMismatch
        }
        guard acknowledgement.count >= 2, acknowledgement[1] == 0x01 else {
            throw JoyCon2ProtocolError.writeUnverified
        }
        return after
    }

    private func keepPlayerLightOn() async throws {
        if Date().timeIntervalSince(lastPlayerLight) > 10 {
            try await sendPlayerLight()
        }
    }

    private func sendPlayerLight() async throws {
        _ = try await bluetooth.request(
            JoyCon2Protocol.playerLightCommand,
            timeout: 1.5,
            matching: { $0.first == 0x09 }
        )
        lastPlayerLight = Date()
    }
}
