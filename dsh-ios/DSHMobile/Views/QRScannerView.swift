import SwiftUI
import UIKit
import AVFoundation

@MainActor
struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let controller = QRScannerViewController()
        controller.onCode = onCode
        controller.onCancel = onCancel
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onCancel: (() -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.yg.dshmobile.qr-session")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let overlayView = ScannerOverlayView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let hintLabel = UILabel()
    private let activity = UIActivityIndicatorView(style: .medium)

    private var configured = false
    private var isConfiguredSuccessfully = false
    private var hasReported = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupOverlay()
        checkPermissionAndConfigure()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startSessionIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        overlayView.frame = view.bounds
    }

    // MARK: - Overlay

    private func setupOverlay() {
        overlayView.isUserInteractionEnabled = false
        overlayView.translatesAutoresizingMaskIntoConstraints = true
        overlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlayView)

        titleLabel.text = "扫描配对二维码"
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.textAlignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        subtitleLabel.text = "对准电脑端「生成配对二维码」显示的二维码"
        subtitleLabel.textColor = UIColor.white.withAlphaComponent(0.78)
        subtitleLabel.font = .systemFont(ofSize: 14, weight: .regular)
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(subtitleLabel)

        hintLabel.text = "仅识别 DSH 移动访问配对链接"
        hintLabel.textColor = UIColor.white.withAlphaComponent(0.72)
        hintLabel.font = .systemFont(ofSize: 13, weight: .medium)
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hintLabel)

        activity.color = .white
        activity.translatesAutoresizingMaskIntoConstraints = false
        activity.startAnimating()
        view.addSubview(activity)

        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)), for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.42)
        closeButton.layer.cornerRadius = 20
        closeButton.accessibilityLabel = "关闭扫码"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(closeButton)

        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            closeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            closeButton.widthAnchor.constraint(equalToConstant: 40),
            closeButton.heightAnchor.constraint(equalToConstant: 40),

            titleLabel.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            subtitleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            subtitleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),

            activity.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activity.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            hintLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            hintLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            hintLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28)
        ])
    }

    @objc private func closeTapped() {
        stopSession()
        onCancel?()
    }

    // MARK: - Camera

    private func checkPermissionAndConfigure() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    if granted {
                        self?.configureSession()
                    } else {
                        self?.showCameraUnavailable("未获得相机权限。请在系统设置中允许访问相机，或返回改用粘贴配对链接。")
                    }
                }
            }
        default:
            showCameraUnavailable("相机权限已关闭。请在系统设置中允许访问相机，或返回改用粘贴配对链接。")
        }
    }

    private func configureSession() {
        guard !configured else {
            startSessionIfNeeded()
            return
        }
        configured = true
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .high

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                Task { @MainActor [weak self] in
                    self?.showCameraUnavailable("当前设备没有可用相机，请返回改用粘贴配对链接。")
                }
                return
            }
            self.session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard self.session.canAddOutput(output) else {
                self.session.commitConfiguration()
                Task { @MainActor [weak self] in
                    self?.showCameraUnavailable("二维码识别启动失败，请返回改用粘贴配对链接。")
                }
                return
            }
            self.session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }
            self.session.commitConfiguration()

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConfiguredSuccessfully = true
                let layer = AVCaptureVideoPreviewLayer(session: self.session)
                layer.videoGravity = .resizeAspectFill
                layer.frame = self.view.bounds
                self.view.layer.insertSublayer(layer, at: 0)
                self.previewLayer = layer
                self.activity.stopAnimating()
                self.startSessionIfNeeded()
            }
        }
    }

    private func showCameraUnavailable(_ message: String) {
        activity.stopAnimating()
        hintLabel.text = message
        hintLabel.textColor = .white
    }

    private func startSessionIfNeeded() {
        guard configured, isConfiguredSuccessfully, !hasReported else { return }
        sessionQueue.async { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !hasReported else { return }
        for object in metadataObjects {
            guard let codeObject = object as? AVMetadataMachineReadableCodeObject,
                  codeObject.type == .qr,
                  let value = codeObject.stringValue,
                  !value.isEmpty else { continue }
            hasReported = true
            stopSession()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onCode?(value)
            return
        }
    }
}

/// Draws a darkened mask with a clear square cutout plus four rounded corner brackets.
final class ScannerOverlayView: UIView {
    private let maskLayer = CAShapeLayer()
    private let cornersLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        maskLayer.fillRule = .evenOdd
        maskLayer.fillColor = UIColor.black.withAlphaComponent(0.52).cgColor
        layer.addSublayer(maskLayer)

        cornersLayer.fillColor = UIColor.clear.cgColor
        cornersLayer.strokeColor = UIColor.white.cgColor
        cornersLayer.lineWidth = 4
        cornersLayer.lineCap = .round
        cornersLayer.lineJoin = .round
        layer.addSublayer(cornersLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(min(bounds.width, bounds.height) * 0.68, 290)
        let scanRect = CGRect(
            x: (bounds.width - side) / 2,
            y: max(bounds.height * 0.28, (bounds.height - side) / 2 - 20),
            width: side,
            height: side
        )
        let cutout = UIBezierPath(roundedRect: scanRect, cornerRadius: 26)

        let maskPath = UIBezierPath(rect: bounds)
        maskPath.append(cutout)
        maskLayer.frame = bounds
        maskLayer.path = maskPath.cgPath

        let cornerLength: CGFloat = 30
        let radius: CGFloat = 26
        let path = UIBezierPath()

        // Top-left
        path.move(to: CGPoint(x: scanRect.minX, y: scanRect.minY + radius + cornerLength))
        path.addLine(to: CGPoint(x: scanRect.minX, y: scanRect.minY + radius))
        path.addArc(withCenter: CGPoint(x: scanRect.minX + radius, y: scanRect.minY + radius), radius: radius, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: true)
        path.addLine(to: CGPoint(x: scanRect.minX + radius + cornerLength, y: scanRect.minY))

        // Top-right
        path.move(to: CGPoint(x: scanRect.maxX - radius - cornerLength, y: scanRect.minY))
        path.addLine(to: CGPoint(x: scanRect.maxX - radius, y: scanRect.minY))
        path.addArc(withCenter: CGPoint(x: scanRect.maxX - radius, y: scanRect.minY + radius), radius: radius, startAngle: 1.5 * .pi, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: scanRect.maxX, y: scanRect.minY + radius + cornerLength))

        // Bottom-right
        path.move(to: CGPoint(x: scanRect.maxX, y: scanRect.maxY - radius - cornerLength))
        path.addLine(to: CGPoint(x: scanRect.maxX, y: scanRect.maxY - radius))
        path.addArc(withCenter: CGPoint(x: scanRect.maxX - radius, y: scanRect.maxY - radius), radius: radius, startAngle: 0, endAngle: 0.5 * .pi, clockwise: true)
        path.addLine(to: CGPoint(x: scanRect.maxX - radius - cornerLength, y: scanRect.maxY))

        // Bottom-left
        path.move(to: CGPoint(x: scanRect.minX + radius + cornerLength, y: scanRect.maxY))
        path.addLine(to: CGPoint(x: scanRect.minX + radius, y: scanRect.maxY))
        path.addArc(withCenter: CGPoint(x: scanRect.minX + radius, y: scanRect.maxY - radius), radius: radius, startAngle: 0.5 * .pi, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: scanRect.minX, y: scanRect.maxY - radius - cornerLength))

        cornersLayer.frame = bounds
        cornersLayer.path = path.cgPath
    }
}
