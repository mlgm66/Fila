import FilaBackendUI
import UIKit

@MainActor
final class PreviewOpening {
    static let budget: TimeInterval = 0.6

    let indicator: UIActivityIndicatorView = {
        let view = UIActivityIndicatorView(style: .medium)
        view.hidesWhenStopped = true
        view.accessibilityLabel = String(localized: "Opening…")
        return view
    }()

    private(set) var isPrepared = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func prepare(within budget: TimeInterval) async {
        guard !isPrepared, !Task.isCancelled else { return }
        if budget > 0 {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.waitForContent() }
                group.addTask { try? await Task.sleep(nanoseconds: UInt64(budget * 1_000_000_000)) }
                await group.next()
                group.cancelAll()
            }
        }
        guard !isPrepared, !Task.isCancelled else { return }
        indicator.startAnimating()
        markPrepared()
    }

    func finish() {
        indicator.stopAnimating()
        markPrepared()
    }

    private func waitForContent() async {
        let ticket = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isPrepared || Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters[ticket] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.waiters.removeValue(forKey: ticket)?.resume() }
        }
    }

    private func markPrepared() {
        isPrepared = true
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

@MainActor
protocol PreviewPreparing: UIViewController, PreparableContent {
    var opening: PreviewOpening { get }
}

extension PreviewPreparing {
    var preparationBudget: TimeInterval { PreviewOpening.budget }
    var isPrepared: Bool { opening.isPrepared }

    func prepare(within budget: TimeInterval) async {
        loadViewIfNeeded()
        await opening.prepare(within: budget)
    }
}
