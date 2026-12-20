// CrossModeAccess.swift — pokimuse
// Which tool domains one chat turn may use. The saved home-mode preference decides the
// domains; the routed active mode only says which mode this turn started in. Pure value
// logic with no UI or runtime state, so the matrix is unit tested directly
// (CrossModeAccessTests).
import Foundation

/// The tool domains allowed in one turn, from the saved mode preference and the turn's active mode.
///
/// - Auto keeps both domains open in the same turn: phone automation and the Muse sandbox can
///   both be declared and called, in either order.
/// - A fixed preference keeps exactly its own domain, whatever the turn was routed to.
struct CrossModeAccess: Equatable, Sendable {
    /// One tool domain a turn can use.
    enum Domain: Equatable, Sendable {
        /// Poki automation: opening and operating iPhone apps.
        case phone
        /// Muse sandbox: the iSH/Alpine Linux sandbox tools.
        case sandbox
    }

    /// The person's saved home-mode choice.
    let preference: PokiMode
    /// The concrete mode this turn runs in (`.poki` or `.muse`). Auto routes it per message.
    let active: PokiMode

    init(preference: PokiMode, active: PokiMode) {
        self.preference = preference
        self.active = active
    }

    /// Poki's phone automation tools may be declared and run.
    var allowsPhoneTools: Bool { preference != .muse }
    /// The Muse sandbox tools may be declared and run.
    var allowsSandboxTools: Bool { preference != .poki }
    /// Both domains in this one turn: only Auto.
    var isCrossMode: Bool { allowsPhoneTools && allowsSandboxTools }
    /// Only the phone domain: a fixed Poki preference.
    var isPhoneOnly: Bool { allowsPhoneTools && !allowsSandboxTools }
    /// Only the sandbox domain: a fixed Muse preference.
    var isSandboxOnly: Bool { allowsSandboxTools && !allowsPhoneTools }

    /// Whether a whole domain is available this turn.
    func allows(_ domain: Domain) -> Bool {
        switch domain {
        case .phone: allowsPhoneTools
        case .sandbox: allowsSandboxTools
        }
    }

    /// Whether one named tool may run this turn. Muse sandbox tool names are classified by
    /// `MuseSandboxTools.handles`; every other name belongs to the phone catalog.
    func allows(toolName name: String) -> Bool {
        allows(MuseSandboxTools.handles(name) ? .sandbox : .phone)
    }

    /// Whether every named tool may run this turn, in the order given. A cross-mode turn passes
    /// for a phone tool followed by a sandbox tool and for the reverse order.
    func allowsAll(toolNames names: [String]) -> Bool {
        names.allSatisfy { allows(toolName: $0) }
    }
}
