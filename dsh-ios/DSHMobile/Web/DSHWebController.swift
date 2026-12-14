import Foundation
import Combine

/// Observable UI state shared between the SwiftUI WebScreen and its WKWebView coordinator.
final class DSHWebController: ObservableObject {
    @Published var isLoading: Bool = true
    @Published var showLaunchOverlay: Bool = true
    @Published var errorMessage: String?
    @Published var canGoBack: Bool = false
    @Published var hasLoadedOnce: Bool = false
    @Published var toast: String?

    weak var coordinator: DSHWebCoordinator?

    func reloadCurrent() { coordinator?.userReload() }
    func retry() { coordinator?.retryLoad() }
    func goBack() { coordinator?.goBackInHistory() }
    func renewSession() { coordinator?.manualRenew() }
    func clearSiteDataAndReload() { coordinator?.clearSiteDataAndReload() }
}
