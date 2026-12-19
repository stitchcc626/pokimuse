// MuseTerminalEntry.swift — pokimuse
// A request to show the built-in iSH Linux terminal on demand (from the mode menu and home picker).
// Choosing a mode never opens the terminal: the mode menu and the home picker only switch modes.
import SwiftUI

extension EnvironmentValues {
    @Entry var openMuseTerminal: (() -> Void)? = nil
}
