import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var model: AppModel
    @ObservedObject private var bluetooth: JoyConBluetoothManager
    @State private var showingWriteConfirmation = false
    @State private var showingRestoreConfirmation = false

    init() {
        let appModel = AppModel()
        _model = StateObject(wrappedValue: appModel)
        _bluetooth = ObservedObject(wrappedValue: appModel.bluetooth)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.025, green: 0.055, blue: 0.105), Color(red: 0.045, green: 0.09, blue: 0.16)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        header
                        connectionCard
                        if let identity = model.identity {
                            controllerCard(identity)
                            colorEditor(identity)
                            backupCard
                            safetyCard
                        } else {
                            gettingStartedCard
                        }
                        if let message = model.operationMessage, !message.isEmpty {
                            messageCard(message)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .alert("Atenção", isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { if !$0 { model.alertMessage = nil } }
            )) {
                Button("Entendi", role: .cancel) { model.alertMessage = nil }
            } message: {
                Text(model.alertMessage ?? "")
            }
            .confirmationDialog(
                "Gravar as novas cores?",
                isPresented: $showingWriteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Gravar cores", role: .destructive) {
                    Task { await model.writeColors() }
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("O app só continuará se encontrar um backup íntegro deste controle e confirmar que a memória não mudou fora dos campos de cor.")
            }
            .confirmationDialog(
                "Restaurar as cores do backup?",
                isPresented: $showingRestoreConfirmation,
                titleVisibility: .visible
            ) {
                Button("Restaurar cores originais", role: .destructive) {
                    Task { await model.restoreOriginalColors() }
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("O app usará o backup mais recente que ainda corresponda à memória atual e restaurará somente os bytes do perfil de cores.")
            }
            .onChange(of: model.isBusy) { _, busy in
                UIApplication.shared.isIdleTimerDisabled = busy
            }
            .onChange(of: bluetooth.isConnected) { wasConnected, isConnected in
                if wasConnected && !isConnected {
                    model.handleUnexpectedDisconnect()
                }
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.blue.opacity(0.2))
                    .frame(width: 54, height: 54)
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color(red: 0.55, green: 0.76, blue: 1))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("JoyCon Color Studio")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Personalize as cores exibidas no Switch 2")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.58))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Bluetooth LE", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Circle()
                    .fill(bluetooth.bluetoothReady ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(bluetooth.bluetoothReady ? "Disponível" : "Indisponível")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
            }
            Text(bluetooth.statusMessage)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)

            if model.identity == nil {
                Button {
                    model.scan()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: bluetooth.isScanning ? "dot.radiowaves.left.and.right" : "magnifyingglass")
                        Text(bluetooth.isScanning ? "Procurando controles…" : "Procurar Joy-Con 2")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.blue, in: RoundedRectangle(cornerRadius: 13))
                }
                .disabled(!bluetooth.bluetoothReady || model.isBusy)

                if !bluetooth.nearbyControllers.isEmpty {
                    VStack(spacing: 9) {
                        ForEach(bluetooth.nearbyControllers) { device in
                            Button {
                                Task { await model.connect(to: device) }
                            } label: {
                                HStack {
                                    Image(systemName: "gamecontroller")
                                        .foregroundStyle(Color.cyan)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(device.side.title)
                                            .foregroundStyle(.white)
                                            .font(.system(size: 14, weight: .semibold))
                                        Text(device.name)
                                            .foregroundStyle(.white.opacity(0.5))
                                            .font(.system(size: 11))
                                    }
                                    Spacer()
                                    Text("Conectar")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.cyan)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.35))
                                }
                                .padding(12)
                                .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .disabled(model.isBusy)
                        }
                    }
                }
            } else {
                Button(role: .destructive) {
                    model.disconnect()
                } label: {
                    Label("Desconectar controle", systemImage: "xmark.circle")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .cardSurface()
    }

    private func controllerCard(_ identity: ControllerIdentity) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("CONTROLE CONECTADO")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.3)
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
                Text(identity.side.shortTitle)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.cyan)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.cyan.opacity(0.12), in: Capsule())
            }
            Text(identity.side.title)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            HStack {
                Label("Serial \(identity.maskedSerial)", systemImage: "number")
                Spacer()
                Text("Perfil \(identity.profileType)")
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.5))
            HStack(spacing: 7) {
                ForEach(Array(identity.colors.enumerated()), id: \.offset) { _, color in
                    RoundedRectangle(cornerRadius: 7)
                        .fill(color.swiftUIColor)
                        .frame(height: 26)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.15), lineWidth: 1))
                }
            }
        }
        .cardSurface()
    }

    private func colorEditor(_ identity: ControllerIdentity) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Personalizar cores")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                Spacer()
                Button("Redefinir") { model.resetPreviewToCurrent() }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.cyan)
            }

            if identity.colors.isEmpty {
                Text("Este perfil não possui cores personalizáveis armazenadas. O app não tentará forçar um formato diferente.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.62))
            } else {
                ForEach(Array(model.selectedColors.enumerated()), id: \.offset) { index, color in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 9)
                            .fill(color.swiftUIColor)
                            .frame(width: 43, height: 43)
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(.white.opacity(0.17), lineWidth: 1))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(index < identity.colorLabels.count ? identity.colorLabels[index] : "Cor \(index + 1)")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                            Text(color.hex)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.48))
                        }
                        Spacer()
                        ColorPicker("", selection: Binding(
                            get: { color.swiftUIColor },
                            set: { model.setColor($0, at: index) }
                        ), supportsOpacity: false)
                        .labelsHidden()
                        .tint(Color.cyan)
                    }
                }

                Button {
                    showingWriteConfirmation = true
                } label: {
                    HStack {
                        Image(systemName: "square.and.arrow.down.fill")
                        Text("Gravar novas cores")
                    }
                    .font(.system(size: 15, weight: .bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(model.canWriteColors ? Color.blue : Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
                    .foregroundStyle(model.canWriteColors ? .white : .white.opacity(0.35))
                }
                .disabled(!model.canWriteColors)
            }
        }
        .cardSurface()
    }

    private var backupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Backup SPI", systemImage: "externaldrive.fill")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Text("2 MB")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.cyan)
            }
            Text("O backup lê a memória completa, incluindo dados de identificação e chaves Bluetooth. Ele é guardado no espaço privado do app e não é incluído no backup do iCloud.")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.62))
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("Backups verificados")
                    .foregroundStyle(.white.opacity(0.65))
                Spacer()
                Text("\(model.backupCount)")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
            }
            .font(.system(size: 13))

            if model.isBusy && model.backupProgress > 0 {
                ProgressView(value: model.backupProgress)
                    .tint(Color.cyan)
                Text("\(Int(model.backupProgress * 100))% concluído")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
            }

            Button {
                Task { await model.createBackup() }
            } label: {
                Label(model.backupCount > 0 ? "Criar novo backup" : "Fazer backup antes de editar", systemImage: "lock.shield")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(model.isBusy)

            Button {
                showingRestoreConfirmation = true
            } label: {
                Label("Restaurar cores do backup compatível", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.cyan)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
            }
            .disabled(model.backupCount == 0 || model.isBusy || model.isWriteLocked)
        }
        .cardSurface()
    }

    private var safetyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Importante", systemImage: "exclamationmark.shield.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.orange)
            Text("Esta alteração muda as cores que o Switch 2 desenha na interface; não muda a cor física do plástico. Depois de gravar, será necessário emparelhar o controle novamente com o console.")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
            if model.isWriteLocked {
                Text("GRAVAÇÃO BLOQUEADA POR SEGURANÇA")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(0.8)
                    .foregroundStyle(Color.red)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.orange.opacity(0.18), lineWidth: 1))
    }

    private var gettingStartedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Como conectar")
                .font(.system(size: 17, weight: .bold, design: .rounded))
            Label("Ative o Bluetooth nos Ajustes do iPhone.", systemImage: "1.circle.fill")
            Label("Toque em Procurar Joy-Con 2.", systemImage: "2.circle.fill")
            Label("Segure o botão SYNC do controle até ele aparecer.", systemImage: "3.circle.fill")
            Label("Conecte pelo app; não emparelhe primeiro nos Ajustes.", systemImage: "4.circle.fill")
            Text("O reconhecimento depende do anúncio BLE de sincronização do Joy-Con 2.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.top, 3)
        }
        .font(.system(size: 13))
        .foregroundStyle(.white.opacity(0.7))
        .cardSurface()
    }

    private func messageCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            if model.isBusy { ProgressView().tint(.cyan) }
            else { Image(systemName: "info.circle.fill").foregroundStyle(Color.cyan) }
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.72))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(13)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
    }
}

private extension View {
    func cardSurface() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}
