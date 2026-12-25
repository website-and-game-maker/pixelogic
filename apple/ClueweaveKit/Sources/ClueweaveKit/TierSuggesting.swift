// How a per-difficulty surface decides which puzzle to put forward.
//
// Three places show "the puzzle this tier wants you to play": the iOS
// Difficulty widget, the watch Difficulty complication, and the tier screens a
// tap on either lands on. They must agree, so the decision lives here, behind
// one protocol, and every one of them asks the same strategy.
//
// There are two strategies because the two devices know different things:
//
// * The **phone** keeps best scores, so once a tier is finished it can name the
//   puzzle with the most score left to win (`ScoredTierSuggester`).
// * The **watch** keeps completion only (progression-model.md §9). With no
//   scores every finished puzzle ties, so a "replay" pick would just be the
//   tier's first puzzle forever. It says the tier is complete instead
//   (`CompletionTierSuggester`).
//
// Both put an unfinished board in the tier ahead of everything else: if you
// left something half-solved, that is the most useful thing to show.
//
// Pure functions over plain data, so the verifier covers all of it.

import Foundation

/// Why a puzzle was put forward. Drives the label a widget shows above it.
public enum TierSuggestionReason: String, Codable, Sendable, CaseIterable {
    /// An unfinished board in this tier.
    case resume
    /// The first unsolved puzzle in curriculum order.
    case next
    /// The tier is finished; this puzzle has the most score left to win.
    case replay
    /// The tier is finished and there is nothing worth putting forward.
    case complete

    /// The short label above the suggestion.
    public var label: String {
        switch self {
        case .resume: return "Continue"
        case .next: return "Next up"
        case .replay: return "Most score left to win"
        case .complete: return "Tier complete"
        }
    }
}

/// What a strategy picked. `puzzle` is nil only when `reason == .complete`.
public struct TierSuggestion: Sendable {
    public var puzzle: Puzzle?
    public var reason: TierSuggestionReason

    public init(puzzle: Puzzle?, reason: TierSuggestionReason) {
        self.puzzle = puzzle
        self.reason = reason
    }

    /// Where tapping the suggestion should go. An unfinished board uses
    /// `resume`, so a stale widget falls back to the menu instead of silently
    /// starting a fresh board (see `ClueweaveLink.resume`).
    public var link: ClueweaveLink? {
        guard let p = puzzle else { return nil }
        return reason == .resume ? .resume(p.id) : .puzzle(p.id)
    }
}

/// Everything a strategy may look at for one tier.
public struct TierContext: Sendable {
    public var tier: Difficulty
    public var library: [Puzzle]
    public var completed: Set<String>
    public var bestScores: [String: Int]
    /// Ids of unfinished boards, most recently saved first. Ids that are not
    /// library puzzles in this tier (custom art, other tiers) are ignored.
    public var inProgress: [String]

    public init(
        tier: Difficulty,
        library: [Puzzle],
        completed: Set<String>,
        bestScores: [String: Int] = [:],
        inProgress: [String] = []
    ) {
        self.tier = tier
        self.library = library
        self.completed = completed
        self.bestScores = bestScores
        self.inProgress = inProgress
    }

    /// This tier's puzzles in curriculum order.
    public var ordered: [Puzzle] {
        curriculumOrder(library).filter { $0.difficulty == tier }
    }
}

/// A policy for what a per-difficulty surface shows.
public protocol TierSuggesting: Sendable {
    /// nil means the tier has no puzzles at all.
    func suggest(_ context: TierContext) -> TierSuggestion?
}

extension TierSuggesting {
    /// The two steps every strategy shares: an unfinished board in the tier,
    /// then the first unsolved puzzle in curriculum order. nil when neither
    /// exists, which leaves the "tier is finished" case to the strategy.
    public func resumeOrNext(_ ordered: [Puzzle], _ context: TierContext) -> TierSuggestion? {
        for id in context.inProgress {
            if let p = ordered.first(where: { $0.id == id }) {
                return TierSuggestion(puzzle: p, reason: .resume)
            }
        }
        if let next = ordered.first(where: { !context.completed.contains($0.id) }) {
            return TierSuggestion(puzzle: next, reason: .next)
        }
        return nil
    }
}

/// The phone's policy. A finished tier offers the puzzle with the most score
/// left to win, using `recommend()`'s own gain formula
/// (`(100 − best) × tier weight × badge multiplier`) so the two can never
/// disagree about what "worth replaying" means. Ties keep the earlier
/// curriculum index.
public struct ScoredTierSuggester: TierSuggesting {
    public init() {}

    public func suggest(_ context: TierContext) -> TierSuggestion? {
        let ordered = context.ordered
        guard !ordered.isEmpty else { return nil }
        if let s = resumeOrNext(ordered, context) { return s }

        var best: (puzzle: Puzzle, gain: Double)?
        for p in ordered {
            let gain = Double(100 - (context.bestScores[p.id] ?? 0))
                * p.difficulty.weight
                * badgeWeightMultiplier(puzzleBadges(p))
            if best == nil || gain > best!.gain {
                best = (p, gain)
            }
        }
        guard let pick = best else { return nil }
        // Every puzzle at 100: nothing left to win, so don't pretend otherwise.
        if pick.gain <= 0 { return TierSuggestion(puzzle: nil, reason: .complete) }
        return TierSuggestion(puzzle: pick.puzzle, reason: .replay)
    }
}

/// The watch's policy. It keeps no scores, so a finished tier is simply
/// complete: there is no honest way to rank one solved puzzle over another.
public struct CompletionTierSuggester: TierSuggesting {
    public init() {}

    public func suggest(_ context: TierContext) -> TierSuggestion? {
        let ordered = context.ordered
        guard !ordered.isEmpty else { return nil }
        return resumeOrNext(ordered, context) ?? TierSuggestion(puzzle: nil, reason: .complete)
    }
}

/// The phone's pick for a tier, ignoring unfinished boards. Kept for callers
/// that only want "next or replay"; new code should ask a `TierSuggesting`.
public func tierSuggestion(
    _ tier: Difficulty,
    _ library: [Puzzle],
    _ completed: Set<String>,
    _ bestScores: [String: Int]
) -> Puzzle? {
    ScoredTierSuggester().suggest(TierContext(
        tier: tier, library: library, completed: completed, bestScores: bestScores
    ))?.puzzle
}
