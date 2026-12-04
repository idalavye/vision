import AppKit
import SwiftUI

// The pictures of a task's pieces. The data is made up: no repository is read and no session is started.

extension Snapshotter {
    private static func piece(_ number: Int, _ title: String, _ state: String, ahead: Int? = nil, clean: Bool? = nil, said: String = "", conflicts: [String] = [], test: Piece.Test? = nil, note: String? = nil, actions: [String] = []) -> Piece {
        let started = state != "drafted"
        let slug = title.lowercased().replacingOccurrences(of: " ", with: "-")
        let worktree = started && state != "discarded" ? "/Users/you/.vision/extension-data/delegation/worktrees/payments-t-1-\(number)" : nil
        return Piece(
            id: "T-1.\(number)", number: number, title: title,
            brief: "Retry a capture that failed on a network error, three times with backoff. Cover it with a test. Done when the capture tests pass.",
            state: state, base: started ? "main" : nil, branch: started ? "vision/t-1-\(number)-\(slug)" : nil, worktree: worktree,
            session: started ? "T-1 piece \(number): \(title)" : nil, ahead: ahead, clean: clean, said: said, conflicts: conflicts, test: test,
            command: worktree != nil && state != "running" ? "cd \(worktree ?? "") && pi --session 9f1c2a7e" : nil, note: note, actions: actions
        )
    }

    static func pieces(to folder: URL, model: AppModel) async {
        let repo = TaskPieces.Repo(path: "/Users/you/work/payments", base: "main", test: "npm test")
        let working = TaskPieces(repo: repo, pieces: [
            piece(1, "Retry captures", "drafted", note: "Waiting on you: Start adds a worktree from main and runs pi on this brief. It runs commands without asking.", actions: ["start", "discard"]),
            piece(2, "Log retries", "running", ahead: 1, clean: false, actions: ["discard"]),
            piece(3, "Config for TTL", "finished", ahead: 2, clean: true, said: "Moved the TTL into config. I did not run the integration tests.", note: "Waiting on you: merge it into main, or discard it. Merge then runs “npm test”.", actions: ["merge", "discard"]),
            piece(4, "Alert on failures", "failed", ahead: 0, clean: true, said: "No API key found for the selected model.", note: "Waiting on you: the session stopped with an error. Start it again, or discard the piece.", actions: ["start", "discard"]),
        ])
        let merging = TaskPieces(repo: repo, pieces: [
            piece(5, "Rename store", "finished", ahead: 3, clean: true, conflicts: ["store/store.go", "store/store_test.go"], note: "The merge hit conflicts and was undone. Fix the branch in its worktree and merge again, or resolve by hand.", actions: ["merge", "resolve", "discard"]),
            piece(6, "Split handler", "resolving", ahead: 1, clean: true, conflicts: ["api/handler.go"], note: "Waiting on you: resolve the conflicts in ~/work/payments and commit. To give up, run “git merge --abort” there."),
            piece(7, "Round amounts", "merged", test: Piece.Test(command: "npm test", state: "failed", output: "✖ rounds half to even\n  expected 12.34, got 12.35\n\n1 of 48 tests failed"), note: "The tests failed after the merge. The merge stays in main.", actions: ["test", "remove"]),
            piece(8, "Docs for retries", "merged", test: Piece.Test(command: "npm test", state: "passed", output: ""), note: "Merged. Remove the worktree when you no longer need it.", actions: ["test", "remove"]),
            piece(9, "Try a queue", "discarded", note: "The branch vision/t-1-9-try-a-queue is kept.", actions: ["deleteBranch"]),
        ])

        // Away from any task, so nothing the core says replaces the sample.
        model.route = .home
        let states: [(name: String, data: TaskPieces, repo: Bool, add: Bool)] = [
            ("none", TaskPieces(repo: nil, pieces: []), false, false),
            ("repo", TaskPieces(repo: nil, pieces: []), true, false),
            ("add", TaskPieces(repo: repo, pieces: []), false, true),
            ("working", working, false, false),
            ("merging", merging, false, false),
        ]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            for state in states {
                model.pieces["sample"] = state.data
                let section = PiecesSection(task: "sample", repo: state.repo, add: state.add)
                    .padding(24).frame(width: 800, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .background(P.bg).foregroundStyle(P.text).environment(model)
                await picture(section, appearance, folder.appendingPathComponent("pieces-\(state.name)-\(suffix).png"))
            }

            let running = working.pieces[1]
            let asked = PieceConfirmation.alert(for: running, action: "discard").alert
            asked.window.appearance = NSAppearance(named: appearance)
            asked.layout()
            if appearance == .aqua {
                let keys = asked.buttons.map(\.keyEquivalent)
                print("pieces: \(keys == ["", "", "\u{1b}"] ? "ok" : "FAIL") Return presses nothing before a piece is discarded")
            }
            try? await Task.sleep(for: .milliseconds(300))
            if let view = asked.window.contentView {
                write(view, to: folder.appendingPathComponent("pieces-discard-\(suffix).png"), over: .windowBackgroundColor, appearance: asked.window.appearance)
            }
        }
        model.pieces["sample"] = nil

        // The whole path against the throwaway core: a repository, a piece, and what it refuses.
        func check(_ ok: Bool, _ what: String) { print("pieces: \(ok ? "ok" : "FAIL") \(what)") }
        guard let task = model.tasks.first else { return check(false, "there is a task to split") }
        await model.open(task.id)
        check(model.pieces[task.id] == TaskPieces(repo: nil, pieces: []), "a task starts with no repository and no pieces")
        let refused = await model.pressPiece("setRepo", task: task.id, ["taskId": .string(task.id), "path": .string(folder.path + "/nowhere")])
        check(refused == "Give the full path of a folder on this Mac.", "a folder that is not there is refused in a sentence")
        let added = await model.pressPiece("add", task: task.id, ["taskId": .string(task.id), "title": "Retry captures", "brief": "Retry a failed capture."])
        check(added == nil && model.pieces[task.id]?.pieces.first?.state == "drafted", "a piece is added as drafted")
        model.route = .home
    }
}
