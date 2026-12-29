import SwiftUI
import Foundation
import Combine

@MainActor
final class AppModel: ObservableObject {
    let bluetooth = JoyConBluetoothManager()

    @Published private(set) var identity: ControllerIdentity?
    @Published private(set) var currentFactoryArea: Data?
    @Published private(set) var backupCount = 0
    @Published private(set) var isBusy = false
    @Published private(set) var isWriteLocked = false
    @Published private(set) var backupProgress = 0.0
    @Published private(set) var operationMessage: String?
    @Published private(set) var lastBackupDate: Date?
    @Published var selectedColors: [RGBColor] = []
    @Published var alertMessage: String?

    private var session: JoyCon2Session?
    private var backupStore: BackupStore?

    init() {
        do {
            backupStore = try BackupStore()
        } catch {
            alertMessage = "Não foi possível preparar o armazenamento seguro de backups: \(error.localizedDescription)"
        }
    }

    var canEditColors: Bool {
        guard let identity else { return false }
        return !identity.colors.isEmpty && selectedColors.count == identity.colors.count
    }

    var canWriteColors: Bool {
        guard let identity, canEditColors, backupCount > 0, !isWriteLocked, !isBusy,
              let currentFactoryArea else { return false }
        guard let desired = try? JoyCon2Protocol.replacingColors(in: currentFactoryArea, colors: selectedColors) else { return false }
        return desired != currentFactoryArea
    }

    func scan() {
        bluetooth.startScan()
    }

    func stopScan() {
        bluetooth.stopScan()
    }

    func connect(to device: NearbyJoyCon) async {
        guard !isBusy else { return }
        isBusy = true
        operationMessage = "Conectando e lendo os dados de identificação…"
        defer { isBusy = false }

        do {
            try await bluetooth.connect(to: device)
            let newSession = JoyCon2Session(bluetooth: bluetooth)
            let factoryArea = try await newSession.readFactoryArea()
            let newIdentity = try JoyCon2Protocol.identify(factoryArea: factoryArea)
            guard newIdentity.side == device.side else {
                throw JoyCon2ProtocolError.unsupportedController
            }
            session = newSession
            identity = newIdentity
            currentFactoryArea = factoryArea
            selectedColors = newIdentity.colors
            refreshBackups()
            operationMessage = newIdentity.colors.isEmpty
                ? "O Switch não está usando um perfil de cores gravado neste controle. A edição ficará indisponível."
                : "Controle identificado. Faça um backup antes de gravar qualquer alteração."
        } catch {
            bluetooth.disconnect()
            session = nil
            identity = nil
            currentFactoryArea = nil
            operationMessage = nil
            alertMessage = error.localizedDescription
        }
    }

    func disconnect() {
        bluetooth.disconnect()
        clearConnectedController(message: nil)
    }

    func handleUnexpectedDisconnect() {
        guard identity != nil else { return }
        clearConnectedController(message: "O controle desconectou. Conecte novamente antes de continuar.")
    }

    private func clearConnectedController(message: String?) {
        session = nil
        identity = nil
        currentFactoryArea = nil
        selectedColors = []
        backupCount = 0
        isWriteLocked = false
        operationMessage = message
    }

    func setColor(_ color: Color, at index: Int) {
        guard selectedColors.indices.contains(index) else { return }
        selectedColors[index] = RGBColor(color)
    }

    func resetPreviewToCurrent() {
        selectedColors = identity?.colors ?? []
    }

    func createBackup() async {
        guard !isBusy, let identity, let session, let backupStore else { return }
        isBusy = true
        backupProgress = 0
        operationMessage = "Backup completo em andamento. Mantenha o app aberto e o iPhone próximo ao controle."
        defer { isBusy = false }

        do {
            let record = try await backupStore.createBackup(using: session, identity: identity) { [weak self] value in
                self?.backupProgress = value
            }
            lastBackupDate = record.createdAt
            refreshBackups()
            operationMessage = "Backup verificado e salvo com SHA-256. O arquivo contém dados privados do controle."
        } catch is CancellationError {
            operationMessage = "Backup pausado. A parte já lida foi preservada para retomada."
        } catch {
            operationMessage = error.localizedDescription
            refreshBackups()
        }
    }

    func writeColors() async {
        await performWrite(
            requestedColors: selectedColors,
            successMessage: "Cores gravadas e verificadas. Emparelhe novamente o controle com o Switch 2."
        )
    }

    func restoreOriginalColors() async {
        await performWrite(
            requestedColors: nil,
            restoreFromBackup: true,
            successMessage: "Cores salvas no backup restauradas e verificadas."
        )
    }

    private func performWrite(
        requestedColors: [RGBColor]?,
        restoreFromBackup: Bool = false,
        successMessage: String
    ) async {
        guard !isBusy,
              let identity,
              let session,
              let backupStore,
              currentFactoryArea != nil else { return }

        guard !backupStore.hasWriteLock(for: identity.serial) else {
            isWriteLocked = true
            alertMessage = "A gravação foi bloqueada porque uma tentativa anterior não passou na verificação de memória. Preserve o backup e não tente gravar novamente neste controle."
            return
        }

        let backups = backupStore.backups(for: identity.serial)
        guard !backups.isEmpty else {
            alertMessage = "Faça um backup completo e verificado deste Joy-Con 2 antes de gravar cores."
            return
        }

        isBusy = true
        backupProgress = 0
        operationMessage = "Validando backup, número de série e memória do controle…"
        defer { isBusy = false }

        do {
            let liveArea = try await session.readFactoryArea()
            let liveIdentity = try JoyCon2Protocol.identify(factoryArea: liveArea)
            guard liveIdentity.serial == identity.serial,
                  liveIdentity.side == identity.side,
                  !liveIdentity.colors.isEmpty else {
                throw JoyCon2ProtocolError.invalidColorCount
            }

            let compatibleBackups = backups.filter { item in
                guard let backupArea = try? JoyCon2Protocol.backupFactoryArea(from: item.1) else { return false }
                return JoyCon2Protocol.sameExceptColors(backupArea, liveArea, colorCount: liveIdentity.colors.count)
            }
            guard let matchingBackup = compatibleBackups.last else {
                throw JoyCon2ProtocolError.backupMismatch
            }

            let colors = restoreFromBackup ? matchingBackup.0.colors : (requestedColors ?? [])
            guard colors.count == liveIdentity.colors.count, !colors.isEmpty else {
                throw JoyCon2ProtocolError.invalidColorCount
            }

            var verifiedArea = liveArea
            if !backupStore.hasWriteTest(for: identity.serial) {
                operationMessage = "Primeira gravação: verificando a capacidade de escrita sem alterar as cores…"
                verifiedArea = try await session.writeColors(
                    currentFactoryArea: liveArea,
                    identity: liveIdentity,
                    colors: liveIdentity.colors
                )
                try backupStore.markWriteTested(for: identity.serial)
            }

            operationMessage = "Gravando cores e relendo a memória para verificar…"
            let after = try await session.writeColors(
                currentFactoryArea: verifiedArea,
                identity: liveIdentity,
                colors: colors
            )
            currentFactoryArea = after
            let updatedIdentity = try JoyCon2Protocol.identify(factoryArea: after)
            identityUpdate(updatedIdentity)
            selectedColors = updatedIdentity.colors
            operationMessage = successMessage
        } catch JoyCon2ProtocolError.memoryMismatch {
            backupStore.markWriteLocked(for: identity.serial)
            isWriteLocked = true
            alertMessage = "A leitura após a gravação divergiu fora dos bytes de cor. Por segurança, o JoyCon Color Studio bloqueou novas gravações neste controle. Preserve o backup original."
        } catch {
            operationMessage = error.localizedDescription
            refreshBackups()
        }
    }

    private func identityUpdate(_ updated: ControllerIdentity) {
        identity = updated
    }

    private func refreshBackups() {
        guard let identity, let backupStore else {
            backupCount = 0
            isWriteLocked = false
            return
        }
        let records = backupStore.backups(for: identity.serial)
        backupCount = records.count
        lastBackupDate = records.last?.0.createdAt
        isWriteLocked = backupStore.hasWriteLock(for: identity.serial)
    }
}
