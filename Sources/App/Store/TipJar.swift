import Foundation
import StoreKit

/// The optional “Buy Me a Coffee” tip, sold as a consumable in-app purchase.
/// Only the Mac App Store build offers it; the tip unlocks nothing.
@MainActor
final class TipJar: ObservableObject {
    static let shared = TipJar()
    static let productID = "com.mukund.toolbelt.coffee"

    enum State: Equatable {
        case loading, ready, unavailable, purchasing, thanks, failed(String)
    }

    @Published private(set) var product: Product?
    @Published private(set) var state: State = .loading
    private var updates: Task<Void, Never>?

    /// Starts listening for transactions (e.g. ones approved later, or bought
    /// on another Mac) so each is finished, then loads the product.
    func start() {
        guard updates == nil else { return }
        updates = Task.detached {
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
            }
        }
        Task { await load() }
    }

    func load() async {
        state = .loading
        do {
            product = try await Product.products(for: [Self.productID]).first
            state = product == nil ? .unavailable : .ready
        } catch {
            state = .unavailable
        }
    }

    func buy() async {
        guard let product else { return }
        state = .purchasing
        do {
            switch try await product.purchase() {
            case .success(let result):
                if case .verified(let transaction) = result {
                    await transaction.finish()
                    state = .thanks
                } else {
                    state = .failed("Apple couldn't verify the purchase.")
                }
            case .pending:
                state = .ready   // waiting for approval (e.g. Ask to Buy); finished in `updates`
            case .userCancelled:
                state = .ready
            @unknown default:
                state = .ready
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
