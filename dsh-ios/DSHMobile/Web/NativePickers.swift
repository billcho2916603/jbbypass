import Foundation
import UIKit
import AVFoundation
import UniformTypeIdentifiers

/// File payload and image helpers for native bridge actions.
@MainActor
enum NativeFileSupport {
    static let maxBridgeFileBytes = 8 * 1024 * 1024
    static let maxClipboardBytes = 256 * 1024

    static func loadFilePayload(from url: URL) throws -> [String: Any] {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        if let size = values?.fileSize, size > maxBridgeFileBytes {
            throw GatewayError(code: "payload_too_large")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw GatewayError(code: "failed")
        }
        guard data.count <= maxBridgeFileBytes else {
            throw GatewayError(code: "payload_too_large")
        }
        let name = sanitizedFilename(url.lastPathComponent, fallback: "file")
        var mime = values?.contentType?.preferredMIMEType
        if mime == nil, !url.pathExtension.isEmpty {
            mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
        }
        return [
            "base64": data.base64EncodedString(),
            "name": name,
            "type": mime ?? "application/octet-stream"
        ]
    }

    static func decodeBase64Payload(_ object: [String: Any], fallbackName: String = "file") throws -> (data: Data, name: String, type: String) {
        guard let raw = object["base64"] as? String else {
            throw GatewayError(code: "bad_message")
        }
        guard raw.utf8.count <= ((maxBridgeFileBytes * 4) / 3) + 32 else {
            throw GatewayError(code: "payload_too_large")
        }
        guard let data = Data(base64Encoded: raw, options: [.ignoreUnknownCharacters]) else {
            throw GatewayError(code: "bad_message")
        }
        guard data.count <= maxBridgeFileBytes else {
            throw GatewayError(code: "payload_too_large")
        }
        let rawName = (object["name"] as? String) ?? fallbackName
        let name = sanitizedFilename(rawName, fallback: fallbackName)
        let rawType = (object["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let extensionType = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType
        let mime = rawType.isEmpty ? (extensionType ?? "application/octet-stream") : rawType
        guard mime.count <= 128 else { throw GatewayError(code: "bad_message") }
        return (data, name, mime)
    }

    static func materializeShareFile(_ object: [String: Any]) throws -> URL {
        let payload = try decodeBase64Payload(object)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DSHMobileShare", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(payload.name)
            try payload.data.write(to: url, options: [.atomic])
            return url
        } catch {
            throw GatewayError(code: "failed")
        }
    }

    static func jpegData(_ image: UIImage, maxBytes: Int) -> Data? {
        for dimension in [4096.0, 2560.0, 1600.0] {
            let resized = resizedImage(image, maxDimension: CGFloat(dimension))
            for quality in [0.86, 0.72, 0.58, 0.45, 0.32] {
                if let data = resized.jpegData(compressionQuality: CGFloat(quality)), data.count <= maxBytes {
                    return data
                }
            }
        }
        return nil
    }

    private static func resizedImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longest = max(pixelWidth, pixelHeight)
        if longest <= maxDimension { return image }
        let ratio = maxDimension / longest
        let target = CGSize(width: max(1, (pixelWidth * ratio).rounded()), height: max(1, (pixelHeight * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

/// Async document picker. Copies the chosen file into the app's sandbox before returning its URL.
@MainActor
final class DocumentPickerCoordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private var continuation: CheckedContinuation<URL?, Never>?
    private var retainedSelf: DocumentPickerCoordinator?

    func pick(contentTypes: [UTType]) async -> URL? {
        guard let host = UIKitHelpers.topViewController() else { return nil }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.retainedSelf = self
            host.present(picker, animated: true) {
                picker.presentationController?.delegate = self
            }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish(urls.first)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(nil)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finish(nil)
    }

    private func finish(_ url: URL?) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: url)
        Task { @MainActor [weak self] in
            self?.retainedSelf = nil
        }
    }
}

/// Async camera capture returning the original UIImage. Permission is requested only when invoked.
@MainActor
final class CameraPickerCoordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private var retainedSelf: CameraPickerCoordinator?

    static func requestCameraAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    func capture() async throws -> UIImage? {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            throw GatewayError(code: "unavailable")
        }
        let granted = await CameraPickerCoordinator.requestCameraAccess()
        guard granted else {
            throw GatewayError(code: "permission_denied")
        }
        guard let host = UIKitHelpers.topViewController() else {
            throw GatewayError(code: "unavailable")
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = ["public.image"]
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.delegate = self
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.retainedSelf = self
            host.present(picker, animated: true)
        }
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true) { [weak self] in
            Task { @MainActor in
                self?.finish(image)
            }
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true) { [weak self] in
            Task { @MainActor in
                self?.finish(nil)
            }
        }
    }

    private func finish(_ image: UIImage?) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: image)
        Task { @MainActor [weak self] in
            self?.retainedSelf = nil
        }
    }
}
