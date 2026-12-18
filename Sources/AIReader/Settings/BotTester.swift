import ReaderCore
import SwiftUI

/// One-click check that an AI bot answers (owner decision 2026-12-11): asks "Reply with OK" through the same
/// runner the sidebar uses and shows the result in plain words. One test per bot at a time.
@MainActor @Observable
final class BotTester {
    static let shared = BotTester()

    enum Result: Equatable {
        case running
        case works
        case failed(String)
    }

    var results: [String: Result] = [:]

    /// Stops every running test (the window that showed them closed).
    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        results = results.filter { $0.value != .running }
    }
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    func test(_ recipe: ToolRecipe, model: String = "") {
        tasks[recipe.id]?.cancel()
        results[recipe.id] = .running
        tasks[recipe.id] = Task { [weak self] in
            // A demo run never starts a real AI app (C20): a short fake "Works.".
            if LaunchOptions.isDemo {
                try? await Task.sleep(for: .milliseconds(800))
                if !Task.isCancelled { self?.results[recipe.id] = .works }
                return
            }
            var reply = ""
            do {
                let provider = try ToolRecipeRunner.testProvider(recipe: recipe, model: model)
                for try await event in provider.stream(ToolRecipeRunner.testRequest) {
                    if case .text(let text) = event { reply += text }
                    if reply.count > 300 { break }
                }
                let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                self?.results[recipe.id] = trimmed.isEmpty
                    ? .failed(L10n.tr("It ran but sent no answer. Try again, or sign in to it."))
                    : .works
            } catch is CancellationError {
                self?.results[recipe.id] = nil
            } catch let error as ReaderError {
                self?.results[recipe.id] = .failed(error.localizedMessage)
            } catch {
                self?.results[recipe.id] = .failed(error.localizedDescription)
            }
        }
    }
}

/// The Test button and its result, for one bot row.
struct BotTestControl: View {
    let recipe: ToolRecipe
    var model: String = ""
    @State private var tester = BotTester.shared

    var body: some View {
        Button(L10n.tr("Test")) { tester.test(recipe, model: model) }
            .controlSize(.small)
            .disabled(tester.results[recipe.id] == .running)
    }
}

/// The result line under a bot's name, when it was tested.
struct BotTestResult: View {
    let recipeID: String
    @State private var tester = BotTester.shared

    var body: some View {
        switch tester.results[recipeID] {
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L10n.tr("Testing\u{2026}")).font(.caption).foregroundStyle(.secondary)
            }
        case .works:
            Label(L10n.tr("Works."), systemImage: "checkmark.circle")
                .font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.orange)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        case nil:
            EmptyView()
        }
    }
}
