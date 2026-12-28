import SwiftUI
import AVFoundation

// Scans the pairing QR code.
struct QRScannerView: View {
    @EnvironmentObject var appState: AppState
    @State private var isScanning = true
    @State private var scannedCode: String?
    
    var body: some View {
        ZStack {
            QRCodeScannerViewController(isScanning: $isScanning, scannedCode: $scannedCode)
                .edgesIgnoringSafeArea(.all)
            
            ScannerOverlay(cutoutSize: 250)
            
            GeometryReader { geometry in
                ScannerCorners(size: 250, thickness: 4, length: 30)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
            .edgesIgnoringSafeArea(.all)
            
            VStack {
                Spacer()
                
                Text("Scan Server QR Code")
                    .font(.title2)
                    .fontWeight(.bold)
                    .foregroundColor(.white)
                    .padding()
                    .background(Color.black.opacity(0.7))
                    .cornerRadius(10)
                    .padding()
            }
        }
        .navigationTitle("Scan QR Code")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("Cancel") {
                    appState.navigateToMain()
                }
            }
        }
        .onValueChange(of: scannedCode) { newValue in
            if let code = newValue, !code.isEmpty {
                handleScannedCode(code)
            }
        }
    }
    
    // MARK: - Using the Code
    private func handleScannedCode(_ code: String) {
        isScanning = false
        
        if appState.isValidServerLink(code) {
            appState.saveServerLink(code)
            appState.navigateToMain()
            appState.connectAgent()
        } else {
            NotificationManager.shared.showAlert(title: "Invalid QR Code", message: "The scanned QR code is not a valid MeshCentral server link")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                isScanning = true
                scannedCode = nil
            }
        }
    }
}

// MARK: - Camera View
struct QRCodeScannerViewController: UIViewControllerRepresentable {
    @Binding var isScanning: Bool
    @Binding var scannedCode: String?
    
    func makeUIViewController(context: Context) -> QRScannerController {
        let controller = QRScannerController()
        controller.delegate = context.coordinator
        return controller
    }
    
    func updateUIViewController(_ uiViewController: QRScannerController, context: Context) {
        if isScanning && !uiViewController.isRunning {
            uiViewController.startScanning()
        } else if !isScanning && uiViewController.isRunning {
            uiViewController.stopScanning()
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, QRScannerDelegate {
        let parent: QRCodeScannerViewController
        
        init(_ parent: QRCodeScannerViewController) {
            self.parent = parent
        }
        
        func qrScannerDidScanCode(_ code: String) {
            parent.scannedCode = code
        }
        
        func qrScannerDidFail(error: Error) {
            print("QR Scanner failed: \(error)")
            NotificationManager.shared.showAlert(title: "Scanner Error", message: error.localizedDescription)
        }
    }
}

// MARK: - Camera
protocol QRScannerDelegate: AnyObject {
    func qrScannerDidScanCode(_ code: String)
    func qrScannerDidFail(error: Error)
}

class QRScannerController: UIViewController {
    weak var delegate: QRScannerDelegate?
    
    private var captureSession: AVCaptureSession?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    
    var isRunning: Bool {
        return captureSession?.isRunning ?? false
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        setupCamera()
    }
    
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.layer.bounds
    }
    
    private func setupCamera() {
        captureSession = AVCaptureSession()
        
        guard let videoCaptureDevice = AVCaptureDevice.default(for: .video) else {
            delegate?.qrScannerDidFail(error: NSError(domain: "QRScanner", code: -1, userInfo: [NSLocalizedDescriptionKey: "No camera available"]))
            return
        }
        
        let videoInput: AVCaptureDeviceInput
        
        do {
            videoInput = try AVCaptureDeviceInput(device: videoCaptureDevice)
        } catch {
            delegate?.qrScannerDidFail(error: error)
            return
        }
        
        if let captureSession = captureSession, captureSession.canAddInput(videoInput) {
            captureSession.addInput(videoInput)
        } else {
            delegate?.qrScannerDidFail(error: NSError(domain: "QRScanner", code: -2, userInfo: [NSLocalizedDescriptionKey: "Could not add video input"]))
            return
        }
        
        let metadataOutput = AVCaptureMetadataOutput()
        
        if let captureSession = captureSession, captureSession.canAddOutput(metadataOutput) {
            captureSession.addOutput(metadataOutput)
            
            metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            metadataOutput.metadataObjectTypes = [.qr]
        } else {
            delegate?.qrScannerDidFail(error: NSError(domain: "QRScanner", code: -3, userInfo: [NSLocalizedDescriptionKey: "Could not add metadata output"]))
            return
        }
        
        previewLayer = AVCaptureVideoPreviewLayer(session: captureSession!)
        previewLayer?.frame = view.layer.bounds
        previewLayer?.videoGravity = .resizeAspectFill
        view.layer.addSublayer(previewLayer!)
        
        startScanning()
    }
    
    func startScanning() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.captureSession?.startRunning()
        }
    }
    
    func stopScanning() {
        captureSession?.stopRunning()
    }
}

// MARK: - Finding a QR Code
extension QRScannerController: AVCaptureMetadataOutputObjectsDelegate {
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        
        guard let metadataObject = metadataObjects.first,
              let readableObject = metadataObject as? AVMetadataMachineReadableCodeObject,
              let stringValue = readableObject.stringValue else {
            return
        }
        
        AudioServicesPlaySystemSound(SystemSoundID(kSystemSoundID_Vibrate))
        delegate?.qrScannerDidScanCode(stringValue)
    }
}

// MARK: - Scanner Frame
struct ScannerOverlay: View {
    let cutoutSize: CGFloat
    
    var body: some View {
        GeometryReader { geometry in
            Path { path in
                path.addRect(CGRect(origin: .zero, size: geometry.size))
                let cutoutX = (geometry.size.width - cutoutSize) / 2
                let cutoutY = (geometry.size.height - cutoutSize) / 2
                let cutoutRect = CGRect(x: cutoutX, y: cutoutY, width: cutoutSize, height: cutoutSize)
                path.addRect(cutoutRect)
            }
            .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
        }
        .edgesIgnoringSafeArea(.all)
    }
}

// MARK: - Frame Corners
struct ScannerCorners: View {
    let size: CGFloat
    let thickness: CGFloat
    let length: CGFloat
    
    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.green)
                        .frame(width: length, height: thickness)
                    Spacer()
                }
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.green)
                        .frame(width: thickness, height: length - thickness)
                    Spacer()
                }
                Spacer()
            }
            .frame(width: size, height: size)
            
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer()
                    Rectangle()
                        .fill(Color.green)
                        .frame(width: length, height: thickness)
                }
                HStack(spacing: 0) {
                    Spacer()
                    Rectangle()
                        .fill(Color.green)
                        .frame(width: thickness, height: length - thickness)
                }
                Spacer()
            }
            .frame(width: size, height: size)
            
            VStack(spacing: 0) {
                Spacer()
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.green)
                        .frame(width: thickness, height: length - thickness)
                    Spacer()
                }
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.green)
                        .frame(width: length, height: thickness)
                    Spacer()
                }
            }
            .frame(width: size, height: size)
            
            VStack(spacing: 0) {
                Spacer()
                HStack(spacing: 0) {
                    Spacer()
                    Rectangle()
                        .fill(Color.green)
                        .frame(width: thickness, height: length - thickness)
                }
                HStack(spacing: 0) {
                    Spacer()
                    Rectangle()
                        .fill(Color.green)
                        .frame(width: length, height: thickness)
                }
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: - Preview
struct QRScannerView_Previews: PreviewProvider {
    static var previews: some View {
        QRScannerView()
            .environmentObject(AppState.shared)
    }
}
