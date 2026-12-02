import SwiftUI

// MARK: - Models

struct Limit {
    let name: String
    let used: Double
    let resetsAt: Date
    let windowMin: Double

    var effective: Double { resetsAt < Date() ? 0 : used }
    var elapsedMin: Double { max(1, windowMin - resetsAt.timeIntervalSinceNow / 60) }
    var elapsedFrac: Double { elapsedMin / windowMin }
    // ponytail: linear pace from window start; switch to rolling-rate from sampled history if bursts mislead
    var projected: Double { effective * windowMin / elapsedMin }
    var hitDate: Date? {
        guard effective > 0, projected > 100 else { return nil }
        return Date().addingTimeInterval((100 - effective) / (effective / elapsedMin) * 60)
    }
}

struct Provider {
    let name: String
    let short: String
    var limits: [Limit]
    var note: String?
    var updated: Date?
    var retryAfter: TimeInterval? // set on HTTP 429: server's Retry-After, if it sent one, else 0
}

struct Row: Identifiable {
    let id: String
    let value: Double
}

struct Day: Identifiable {
    let id: Date
    let cost: Double
}

struct Usage {
    var today = 0.0, week = 0.0, month = 0.0, weekTokens = 0.0
    var days: [Day] = []
    var projects: [Row] = []
    var models: [Row] = []
    var weekProjects: [Row] = []
    var weekModels: [Row] = []
    var hours = [Double](repeating: 0, count: 24)                                      // today, by hour
    var heat = [[Double]](repeating: [Double](repeating: 0, count: 24), count: 7)       // 30 days, Monday-first × hour
    var lastDay: Date?           // most recent day before today with any spend, for the standup line
    var lastDayCost = 0.0
    var lastDaySessions = 0
    var lastDayProjects: [Row] = []
}

/// The Claude Code session written to most recently (subagents included).
struct Live: Equatable {
    let session: String // log path without extension; subagent logs share it
    let project: String
    let cost: Double
    let started: Date
    let active: Bool    // written in the last 20 s: an agent is working right now
    let done: Bool      // newest main-thread reply ended the turn (stop_reason end_turn)
    let turnStart: Date // first reply of the current turn
    let turnCost: Double
    let last: Date      // newest write, used to clear "Claude needs you" once work resumes
    var expired = false // idle longer than the prompt cache lives (5 min, or 1 h for 1-hour cache writes)
    var recache = 0.0   // USD the next reply spends re-writing the whole context into the cache
}

/// One-line island strip that drops out of the notch for a few seconds.
struct Peek: Equatable {
    let id = UUID()
    let icon: String
    let text: String
    let tint: [Color]
    var ring: ResetFx? = nil // reset strips show the spilling ring instead of the icon
}

/// A limit window rolled over: the ring drains from `prev`, spills, sweeps full and settles on `now`.
struct ResetFx: Equatable {
    let prev: Double
    let now: Double
    let start = Date()
    static let length = 2.2
}

struct Entry {
    let ts: Date
    let project: String
    let model: String
    let cost: Double
    let tokens: Double
    var stop: String? = nil // "end_turn" on the reply that finishes a turn, "tool_use" mid-turn
    var session: String? = nil
    var context = 0.0     // input + cache read + cache write tokens: the prompt size of this request
    var cache1h = false   // wrote to the 1-hour cache
}
