//
//  QRScannerView.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import SwiftUI
import AVFoundation

/// QRコードスキャナー画面
struct QRScannerView: View {
    @Environment(\.dismiss) private var dismiss
    let onScanned: (String, String) -> Void  // (cameraId, pairingCode)
    
    @State private var isScanning = true
    @State private var scannedMessage: String?
    @State private var showManualEntry = false
    @State private var manualCameraId = ""
    @State private var manualPairingCode = ""
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack {
                        Color.mioSecondaryBg
                        if isScanning && !showManualEntry {
                            QRCodeScannerRepresentable(onScanned: handleScannedCode)
                                .accessibilityHidden(true)
                        }
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                    Text(scannedMessage ?? String(localized: "scan_qr_prompt"))
                        .font(.body)
                    Button(String(localized: "code_manual_entry")) { showManualEntry = true }
                        .frame(minHeight: 44)
                }
                .padding(16)
            }
            .background(Color.mioPrimary.ignoresSafeArea())
            .foregroundStyle(Color.mioTextPrimary)
            .tint(.mioTextPrimary)
            .navigationTitle(String(localized: "scan_qr", table: "Monitor"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "cancel")) { dismiss() }
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            .sheet(isPresented: $showManualEntry) {
                manualEntrySheet
            }
        }
    }
    
    // MARK: - QRコード処理
    
    private func handleScannedCode(_ code: String) {
        guard isScanning else { return }
        isScanning = false
        
        // JSON文字列をパース（QRコードにはcameraId+pairingCodeのJSONが含まれる）
        if let data = code.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
           let cameraId = json["cameraId"],
           let pairingCode = json["pairingCode"] {
            onScanned(cameraId, pairingCode)
            dismiss()
        } else {
            // パース失敗 → 再スキャン
            scannedMessage = String(localized: "invalid_qr_message")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                scannedMessage = nil
                isScanning = true
            }
        }
    }
    
    // MARK: - 手入力シート
    
    private var manualEntrySheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text(String(localized: "camera_pairing_info"))
                }
                .listRowBackground(Color.mioSecondaryBg)
                Section {
                    TextField(String(localized: "camera_id_placeholder"), text: $manualCameraId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: 44)
                        .accessibilityLabel(String(localized: "camera_id"))
                } header: {
                    Text(String(localized: "camera_id"))
                } footer: {
                    Text(String(localized: "camera_id_hint"))
                }
                .listRowBackground(Color.mioSecondaryBg)
                Section {
                    TextField(String(localized: "pairing_code_placeholder"), text: $manualPairingCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .frame(minHeight: 44)
                        .accessibilityLabel(String(localized: "pairing_code"))
                } header: {
                    Text(String(localized: "pairing_code"))
                } footer: {
                    Text(String(localized: "pairing_code_hint"))
                }
                .listRowBackground(Color.mioSecondaryBg)
                Section {
                    Button(String(localized: "pairing")) {
                        showManualEntry = false
                        onScanned(manualCameraId, manualPairingCode)
                        dismiss()
                    }
                    .frame(minHeight: 44)
                    .disabled(manualCameraId.isEmpty || manualPairingCode.isEmpty)
                }
                .listRowBackground(Color.mioSecondaryBg)
            }
            .scrollContentBackground(.hidden)
            .background(Color.mioPrimary.ignoresSafeArea())
            .foregroundStyle(Color.mioTextPrimary)
            .tint(.mioTextPrimary)
            .navigationTitle(String(localized: "manual_entry_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "cancel")) {
                        showManualEntry = false
                    }
                    .frame(minWidth: 44, minHeight: 44)
                }
            }
        }
    }
}

// MARK: - AVFoundation QRコードスキャナー

struct QRCodeScannerRepresentable: UIViewControllerRepresentable {
    let onScanned: (String) -> Void
    
    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onScanned = onScanned
        return vc
    }
    
    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        uiViewController.onScanned = onScanned
    }

    static func dismantleUIViewController(_ uiViewController: QRScannerViewController, coordinator: ()) {
        uiViewController.stopCamera()
    }
}

class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onScanned: ((String) -> Void)?
    private let captureQueue = DispatchQueue(label: "MioCam.QRScanner")
    private var captureSession: AVCaptureSession?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    
    override func viewDidLoad() {
        super.viewDidLoad()
        setupCamera()
    }
    
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.layer.bounds
    }
    
    private func setupCamera() {
        let session = AVCaptureSession()
        
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            return
        }
        
        if session.canAddInput(input) {
            session.addInput(input)
        }
        
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            output.metadataObjectTypes = [.qr]
        }
        
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.layer.bounds
        view.layer.addSublayer(preview)
        
        captureSession = session
        previewLayer = preview
        
        captureQueue.async {
            session.startRunning()
        }
    }
    
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let metadataObject = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              metadataObject.type == .qr,
              let value = metadataObject.stringValue else {
            return
        }
        
        // 1回だけコールバック
        guard let callback = onScanned else { return }
        stopCamera()
        callback(value)
    }
    
    func stopCamera() {
        onScanned = nil
        guard let session = captureSession else { return }
        captureSession = nil
        captureQueue.async { session.stopRunning() }
    }
}
