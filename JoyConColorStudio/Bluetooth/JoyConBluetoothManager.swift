import Foundation
import CoreBluetooth
import Combine

struct NearbyJoyCon: Identifiable, Hashable {
    let id: UUID
    let name: String
    let side: JoyConSide
}

@MainActor
final class JoyConBluetoothManager: NSObject, ObservableObject {
    @Published private(set) var nearbyControllers: [NearbyJoyCon] = []
    @Published private(set) var bluetoothReady = false
    @Published private(set) var isScanning = false
    @Published private(set) var isConnected = false
    @Published private(set) var statusMessage = "Verificando Bluetooth…"

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var commandCharacteristic: CBCharacteristic?
    private var responseCharacteristic: CBCharacteristic?
    private var connectionContinuation: CheckedContinuation<Void, Error>?
    private var gattContinuation: CheckedContinuation<Void, Error>?
    private var connectionTimeoutTask: Task<Void, Never>?
    private var gattTimeoutTask: Task<Void, Never>?
    private var writeReadyContinuation: CheckedContinuation<Void, Error>?
    private var writeReadyTimeoutTask: Task<Void, Never>?
    private var pendingResponse: PendingResponse?

    private final class PendingResponse {
        let token: UUID
        let matches: (Data) -> Bool
        let continuation: CheckedContinuation<Data, Error>
        var timeoutTask: Task<Void, Never>?

        init(token: UUID, matches: @escaping (Data) -> Bool, continuation: CheckedContinuation<Data, Error>) {
            self.token = token
            self.matches = matches
            self.continuation = continuation
        }
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func startScan() {
        guard central.state == .poweredOn else {
            statusMessage = bluetoothStateDescription
            return
        }
        nearbyControllers.removeAll()
        peripherals.removeAll()
        isScanning = true
        statusMessage = "Procurando Joy-Con 2… Segure SYNC no controle."
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stopScan() {
        central?.stopScan()
        isScanning = false
    }

    func connect(to device: NearbyJoyCon) async throws {
        guard central.state == .poweredOn else { throw BluetoothManagerError.bluetoothUnavailable }
        guard let peripheral = peripherals[device.id] else { throw BluetoothManagerError.deviceUnavailable }
        stopScan()
        activePeripheral = peripheral
        peripheral.delegate = self
        statusMessage = "Conectando ao Joy-Con 2…"

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connectionContinuation = continuation
            connectionTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, self.connectionContinuation != nil else { return }
                self.connectionContinuation?.resume(throwing: BluetoothManagerError.connectionFailed)
                self.connectionContinuation = nil
                self.central.cancelPeripheralConnection(peripheral)
            }
            central.connect(peripheral, options: nil)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            gattContinuation = continuation
            gattTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, self.gattContinuation != nil else { return }
                self.gattContinuation?.resume(throwing: BluetoothManagerError.gattUnavailable)
                self.gattContinuation = nil
                self.central.cancelPeripheralConnection(peripheral)
            }
            peripheral.discoverServices(nil)
        }

        isConnected = true
        statusMessage = "Conectado · \(device.side.title)"
    }

    func disconnect() {
        if let peripheral = activePeripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        failPendingResponse(BluetoothManagerError.disconnected)
        finishWriteReady(.failure(BluetoothManagerError.disconnected))
        activePeripheral = nil
        commandCharacteristic = nil
        responseCharacteristic = nil
        isConnected = false
    }

    func request(
        _ command: Data,
        timeout: TimeInterval = 1.5,
        matching predicate: @escaping (Data) -> Bool
    ) async throws -> Data {
        guard let peripheral = activePeripheral,
              let characteristic = commandCharacteristic,
              isConnected || peripheral.state == .connected else {
            throw BluetoothManagerError.disconnected
        }
        guard pendingResponse == nil else { throw BluetoothManagerError.requestBusy }
        try await waitForWriteCapacity(peripheral)

        return try await withCheckedThrowingContinuation { continuation in
            let token = UUID()
            let pending = PendingResponse(token: token, matches: predicate, continuation: continuation)
            pendingResponse = pending
            pending.timeoutTask = Task { @MainActor [weak self] in
                let nanoseconds = UInt64(max(timeout, 0.1) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard let self, self.pendingResponse?.token == token else { return }
                self.finishPending(.failure(BluetoothManagerError.responseTimeout))
            }
            peripheral.writeValue(command, for: characteristic, type: .withoutResponse)
        }
    }

    private var bluetoothStateDescription: String {
        switch central.state {
        case .poweredOff: return "Bluetooth está desligado. Ative-o nos Ajustes do iPhone."
        case .unauthorized: return "O iOS não autorizou o acesso ao Bluetooth."
        case .unsupported: return "Este dispositivo não oferece Bluetooth LE compatível."
        case .resetting: return "Bluetooth está reiniciando."
        case .poweredOn: return "Bluetooth pronto."
        case .unknown: return "Aguardando o Bluetooth do iPhone…"
        @unknown default: return "Estado de Bluetooth não reconhecido."
        }
    }

    private func waitForWriteCapacity(_ peripheral: CBPeripheral) async throws {
        if peripheral.canSendWriteWithoutResponse { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeReadyContinuation = continuation
            writeReadyTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, self.writeReadyContinuation != nil else { return }
                self.writeReadyContinuation?.resume(throwing: BluetoothManagerError.writeNotReady)
                self.writeReadyContinuation = nil
                self.writeReadyTimeoutTask = nil
            }
        }
    }

    private func finishWriteReady(_ result: Result<Void, Error>) {
        guard let continuation = writeReadyContinuation else { return }
        writeReadyContinuation = nil
        writeReadyTimeoutTask?.cancel()
        writeReadyTimeoutTask = nil
        continuation.resume(with: result)
    }

    private func finishPending(_ result: Result<Data, Error>) {
        guard let pending = pendingResponse else { return }
        pendingResponse = nil
        pending.timeoutTask?.cancel()
        pending.continuation.resume(with: result)
    }

    private func failPendingResponse(_ error: Error) {
        finishPending(.failure(error))
    }

    private func sideFromAdvertisement(_ data: Data?) -> JoyConSide? {
        guard let data else { return nil }
        let bytes = [UInt8](data)
        for offset in [0, 2] where bytes.count >= offset + 16 {
            let vendor = UInt16(bytes[offset + 3]) | (UInt16(bytes[offset + 4]) << 8)
            let product = UInt16(bytes[offset + 5]) | (UInt16(bytes[offset + 6]) << 8)
            let consoleAddress = bytes[(offset + 10)..<(offset + 16)]
            guard vendor == 0x057E, consoleAddress.allSatisfy({ $0 == 0 }) else { continue }
            if product == JoyConSide.left.productID { return .left }
            if product == JoyConSide.right.productID { return .right }
        }
        return nil
    }
}

enum BluetoothManagerError: LocalizedError {
    case bluetoothUnavailable
    case deviceUnavailable
    case connectionFailed
    case gattUnavailable
    case responseTimeout
    case disconnected
    case requestBusy
    case writeNotReady

    var errorDescription: String? {
        switch self {
        case .bluetoothUnavailable: return "Bluetooth não está disponível ou está desligado."
        case .deviceUnavailable: return "O Joy-Con não está mais disponível. Faça uma nova busca."
        case .connectionFailed: return "Não foi possível conectar ao Joy-Con 2."
        case .gattUnavailable: return "O controle não apresentou as características BLE esperadas."
        case .responseTimeout: return "O Joy-Con não respondeu a tempo. Tente novamente."
        case .disconnected: return "A conexão Bluetooth foi encerrada."
        case .requestBusy: return "Já existe uma comunicação em andamento com o controle."
        case .writeNotReady: return "O canal Bluetooth ainda não está pronto para enviar dados."
        }
    }
}

extension JoyConBluetoothManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothReady = central.state == .poweredOn
        statusMessage = bluetoothStateDescription
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        guard let side = sideFromAdvertisement(manufacturerData) else { return }
        peripherals[peripheral.identifier] = peripheral
        let name = peripheral.name ?? side.title
        let device = NearbyJoyCon(id: peripheral.identifier, name: name, side: side)
        if let index = nearbyControllers.firstIndex(where: { $0.id == device.id }) {
            nearbyControllers[index] = device
        } else {
            nearbyControllers.append(device)
            nearbyControllers.sort { $0.side == .left && $1.side == .right }
        }
        statusMessage = "Joy-Con 2 encontrado. Toque em Conectar."
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        connectionContinuation?.resume()
        connectionContinuation = nil
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        gattTimeoutTask?.cancel()
        gattTimeoutTask = nil
        connectionContinuation?.resume(throwing: error ?? BluetoothManagerError.connectionFailed)
        connectionContinuation = nil
        gattContinuation?.resume(throwing: error ?? BluetoothManagerError.connectionFailed)
        gattContinuation = nil
        isConnected = false
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if let continuation = connectionContinuation {
            continuation.resume(throwing: error ?? BluetoothManagerError.disconnected)
            connectionContinuation = nil
        }
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        gattTimeoutTask?.cancel()
        gattTimeoutTask = nil
        isConnected = false
        commandCharacteristic = nil
        responseCharacteristic = nil
        failPendingResponse(error ?? BluetoothManagerError.disconnected)
        finishWriteReady(.failure(error ?? BluetoothManagerError.disconnected))
        if let continuation = gattContinuation {
            continuation.resume(throwing: error ?? BluetoothManagerError.disconnected)
            gattContinuation = nil
        }
        statusMessage = "Joy-Con desconectado."
    }
}

extension JoyConBluetoothManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            gattTimeoutTask?.cancel()
            gattTimeoutTask = nil
            gattContinuation?.resume(throwing: error)
            gattContinuation = nil
            return
        }
        guard let services = peripheral.services, !services.isEmpty else {
            gattTimeoutTask?.cancel()
            gattTimeoutTask = nil
            gattContinuation?.resume(throwing: BluetoothManagerError.gattUnavailable)
            gattContinuation = nil
            return
        }
        for service in services {
            peripheral.discoverCharacteristics([
                CBUUID(string: JoyCon2Protocol.commandCharacteristicUUID),
                CBUUID(string: JoyCon2Protocol.responseCharacteristicUUID)
            ], for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            gattTimeoutTask?.cancel()
            gattTimeoutTask = nil
            gattContinuation?.resume(throwing: error)
            gattContinuation = nil
            return
        }
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == CBUUID(string: JoyCon2Protocol.commandCharacteristicUUID) {
                commandCharacteristic = characteristic
            } else if characteristic.uuid == CBUUID(string: JoyCon2Protocol.responseCharacteristicUUID) {
                responseCharacteristic = characteristic
            }
        }
        if let responseCharacteristic, let commandCharacteristic {
            guard commandCharacteristic.properties.contains(.writeWithoutResponse),
                  responseCharacteristic.properties.contains(.notify) || responseCharacteristic.properties.contains(.indicate) else {
                gattTimeoutTask?.cancel()
                gattTimeoutTask = nil
                gattContinuation?.resume(throwing: BluetoothManagerError.gattUnavailable)
                gattContinuation = nil
                return
            }
            if !responseCharacteristic.isNotifying {
                peripheral.setNotifyValue(true, for: responseCharacteristic)
            } else {
                gattTimeoutTask?.cancel()
                gattTimeoutTask = nil
                gattContinuation?.resume()
                gattContinuation = nil
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard characteristic.uuid == CBUUID(string: JoyCon2Protocol.responseCharacteristicUUID) else { return }
        gattTimeoutTask?.cancel()
        gattTimeoutTask = nil
        if let error {
            gattContinuation?.resume(throwing: error)
            gattContinuation = nil
        } else if characteristic.isNotifying, commandCharacteristic != nil {
            gattContinuation?.resume()
            gattContinuation = nil
        } else {
            gattContinuation?.resume(throwing: BluetoothManagerError.gattUnavailable)
            gattContinuation = nil
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        finishWriteReady(.success(()))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == CBUUID(string: JoyCon2Protocol.responseCharacteristicUUID) else { return }
        if let error {
            failPendingResponse(error)
            return
        }
        guard let value = characteristic.value,
              let pending = pendingResponse,
              pending.matches(value) else { return }
        finishPending(.success(value))
    }
}
