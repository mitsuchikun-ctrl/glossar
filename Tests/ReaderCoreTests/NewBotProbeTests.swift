import Foundation
import Testing
@testable import ReaderCore

private let home = URL(fileURLWithPath: "/Users/tester")
private let noResolve: @Sendable (String) -> String = { $0 }

private final class Tries: @unchecked Sendable {
    // Test-only: appended by the sequential runner calls.
    var recipes: [ToolRecipe] = []
}

@Suite struct NewBotProbeTests {
    @Test func variantsFromName() {
        #expect(NewBotProbe.nameVariants("Grok CLI") == ["grok", "grokcli", "grok-cli"])
        #expect(NewBotProbe.nameVariants("  Kimi ") == ["kimi"])
        #expect(NewBotProbe.nameVariants("Foo Bar") == ["foobar", "foo-bar"])
        #expect(NewBotProbe.nameVariants("!!!").isEmpty)
    }

    @Test func candidatePathsCoverFoldersAndApps() {
        let paths = NewBotProbe.candidatePaths(for: "Grok CLI", home: home, path: "/custom/bin:/usr/bin")
        #expect(paths.contains("/custom/bin/grok"))
        #expect(paths.contains("/Users/tester/.local/bin/grok-cli"))
        #expect(paths.contains("/opt/homebrew/bin/grokcli"))
        #expect(paths.contains("/Users/tester/.cargo/bin/grok"))
        #expect(paths.contains("/Applications/Grok CLI.app/Contents/Helpers/grok"))
        #expect(paths.first == "/custom/bin/grok")
    }

    @Test func safetyRefusesSystemFoldersAndShellNames() {
        #expect(!NewBotProbe.isSafe(path: "/bin/sh", resolve: noResolve))
        #expect(!NewBotProbe.isSafe(path: "/usr/bin/grok", resolve: noResolve))
        #expect(!NewBotProbe.isSafe(path: "/System/Library/x/grok", resolve: noResolve))
        #expect(!NewBotProbe.isSafe(path: "/opt/homebrew/bin/bash", resolve: noResolve))
        #expect(!NewBotProbe.isSafe(path: "/opt/homebrew/bin/grok", resolve: { _ in "/bin/zsh" }))
        #expect(NewBotProbe.isSafe(path: "/opt/homebrew/bin/grok", resolve: noResolve))
    }

    @Test func deniedNamesGiveNoPaths() {
        #expect(NewBotProbe.candidatePaths(for: "rm", home: home, path: "/usr/local/bin").isEmpty)
        #expect(NewBotProbe.candidatePaths(for: "Sudo", home: home, path: nil).isEmpty)
    }

    @Test func moreSystemToolsAreDenied() {
        for name in ["deno", "bun", "pwsh", "tclsh", "expect", "nohup", "nice", "time", "timeout", "git", "docker",
                     "sqlite3", "ditto", "python3.12", "python3.9", "node22", "node-20", "pip3.11", "Python3.13"] {
            #expect(NewBotProbe.isDenied(name), "\(name)")
            #expect(!NewBotProbe.isSafe(path: "/opt/homebrew/bin/\(name)", resolve: noResolve), "\(name)")
            #expect(NewBotProbe.candidatePaths(for: name, home: home, path: "/usr/local/bin").isEmpty, "\(name)")
        }
        // Names that only start like a denied one are fine.
        #expect(!NewBotProbe.isDenied("nodemon"))
        #expect(!NewBotProbe.isDenied("bunny"))
        #expect(!NewBotProbe.isDenied("grok"))
    }

    @Test func folderCheckIgnoresCase() {
        #expect(!NewBotProbe.isSafe(path: "/USR/BIN/grok", resolve: noResolve))
        #expect(!NewBotProbe.isSafe(path: "/system/Library/grok", resolve: noResolve))
        #expect(!NewBotProbe.isSafe(path: "/opt/homebrew/bin/grok", resolve: { _ in "/Bin/grok" }))
    }

    @Test func relativePathEntriesAreIgnored() {
        let paths = NewBotProbe.candidatePaths(for: "grok", home: home, path: ".:bin:../x:/custom/bin")
        #expect(paths.contains("/custom/bin/grok"))
        #expect(!paths.contains { $0.hasPrefix(".") || $0.hasPrefix("bin/") || $0.hasPrefix("../") })
        #expect(paths.allSatisfy { $0.hasPrefix("/") })
    }

    @Test func locateSkipsUnsafeAndMissing() {
        let found = NewBotProbe.locate("grok", home: home, path: "/usr/bin:/opt/homebrew/bin",
                                       isExecutable: { $0 == "/usr/bin/grok" || $0 == "/opt/homebrew/bin/grok" },
                                       resolve: noResolve)
        #expect(found == "/opt/homebrew/bin/grok")
        #expect(NewBotProbe.locate("grok", home: home, path: "/usr/bin", isExecutable: { $0 == "/usr/bin/grok" },
                                   resolve: noResolve) == nil)
    }

    @Test func candidateRecipesInOrder() {
        let list = NewBotProbe.candidateRecipes(name: "Grok CLI", program: "/opt/homebrew/bin/grok")
        #expect(list.map(\.arguments) == [["-p", "{prompt}"], ["exec", "{prompt}"], ["--prompt", "{prompt}"], ["{prompt}"], []])
        #expect(list.last?.input == .stdin)
        #expect(list.allSatisfy { $0.enabled && $0.program == "/opt/homebrew/bin/grok" && $0.id == "grok-cli" })
        #expect(list.allSatisfy { RecipeValidation.problems($0, fileExists: { _ in true }, isExecutable: { _ in true }).isEmpty })
    }

    @Test func goodAnswerNeedsOK() {
        #expect(NewBotProbe.isGoodAnswer("OK"))
        #expect(NewBotProbe.isGoodAnswer("  ok.\n"))
        #expect(!NewBotProbe.isGoodAnswer(""))
        #expect(!NewBotProbe.isGoodAnswer("usage: grok [options]"))
    }

    @Test func notFoundNeverRuns() async {
        let tries = Tries()
        let outcome = await NewBotProbe.run(name: "Grok", home: home, path: "/x", isExecutable: { _ in false },
                                            resolve: noResolve, runner: { r, _ in tries.recipes.append(r); return "OK" })
        #expect(outcome == .notFound)
        #expect(tries.recipes.isEmpty)
    }

    @Test func firstWorkingWayWins() async {
        let tries = Tries()
        let outcome = await NewBotProbe.run(
            name: "Grok", home: home, path: "/x", isExecutable: { $0 == "/x/grok" }, resolve: noResolve,
            runner: { recipe, timeout in
                tries.recipes.append(recipe)
                #expect(timeout <= NewBotProbe.eachTimeout)
                return recipe.arguments == ["exec", "{prompt}"] ? "Ok!" : nil
            })
        guard case .works(let recipe) = outcome else { Issue.record("expected works"); return }
        #expect(recipe.arguments == ["exec", "{prompt}"])
        #expect(tries.recipes.count == 2)
    }

    @Test func noWayWhenNothingAnswersOK() async {
        let tries = Tries()
        let outcome = await NewBotProbe.run(
            name: "Grok", home: home, path: "/x", isExecutable: { $0 == "/x/grok" }, resolve: noResolve,
            runner: { recipe, _ in tries.recipes.append(recipe); return "usage: grok" })
        #expect(outcome == .noWay)
        #expect(tries.recipes.count == 5)
    }

    @Test func totalTimeCapStopsTrying() async {
        let tries = Tries()
        let clock = Clock0()
        let outcome = await NewBotProbe.run(
            name: "Grok", home: home, path: "/x", isExecutable: { $0 == "/x/grok" }, resolve: noResolve,
            now: { clock.tick() },
            runner: { recipe, _ in tries.recipes.append(recipe); return nil })
        #expect(outcome == .noWay)
        #expect(tries.recipes.count < 5)
    }
}

/// A clock that moves 20 s on every reading.
private final class Clock0: @unchecked Sendable {
    var t = 0.0
    func tick() -> Date { defer { t += 20 }; return Date(timeIntervalSince1970: t) }

    @Test func anEchoedQuestionIsNotAnAnswer() {
        #expect(!NewBotProbe.isGoodAnswer("Reply with OK"))
        #expect(!NewBotProbe.isGoodAnswer("Answer in as few words as possible. Reply with OK"))
        #expect(NewBotProbe.isGoodAnswer("OK"))
    }
}
