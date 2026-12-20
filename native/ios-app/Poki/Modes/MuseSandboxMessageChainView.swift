// MuseSandboxMessageChainView.swift — pokimuse
// Per-message execution chain rendered under the last assistant bubble of a Muse/Auto turn.
// It filters the shared runtime timeline to the bubble's turn token (chronological order), reuses
// MuseSandboxExecutionChainView's grouped chain (collapsed by default, expansion remembered per
// sessionID + turnToken), and keeps a live terminal entry in the chain header. Renders nothing
// while the turn has no sandbox items.
import SwiftUI

struct MuseSandboxMessageChainView: View {
    let turnToken: UUID
    var sessionID: String? = nil
    /// Injectable runtime for previews and tests; the shared runtime is used when nil.
    var runtime: MuseSandboxRuntime? = nil

    @Environment(\.openMuseTerminal) private var openMuseTerminal

    private var live: MuseSandboxRuntime { runtime ?? .shared }

    var body: some View {
        let items = MuseSandboxMessageChain.items(in: live.timeline, for: turnToken)
        if !items.isEmpty {
            MuseSandboxExecutionChainView(
                items: items,
                sessionID: sessionID,
                style: .compact,
                maxHeight: MuseSandboxChainPresenter.compactInlineHeight,
                autoScroll: false,
                emptyText: nil,
                showsBulkActions: false,
                terminalAction: { live.requestTerminalOpen(via: openMuseTerminal) }
            )
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, MessageBubbleLayout.assistantHorizontalMargin)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(MuseSandboxChainPresenter.messageChainElementIdentifier(turnToken))
        }
    }
}
