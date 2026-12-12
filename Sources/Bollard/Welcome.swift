import BollardCore
import SwiftUI

/// The first panel after installation: where Bollard lives, what each page is for, and the three
/// choices worth making up front. Every choice stays in the ⋯ menu afterwards.
struct Welcome: View {
  @Bindable var store: Store

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text("Welcome to Bollard").font(.system(size: 20, weight: .semibold))
          Text(
            "Bollard lives in your menu bar. Click its icon or press \(Hotkey.description) to open it from anywhere."
          )
          .font(.system(size: 12)).foregroundStyle(.secondary)
        }
      }
      .padding(.bottom, 20)

      VStack(alignment: .leading, spacing: 14) {
        feature(
          "server.rack", .blue, "Activity",
          "Every server, script and agent job, with its port, project, CPU and memory.")
        feature(
          "safari", .teal, "Previews",
          "Local sites and recent screenshots. Right-click the menu bar icon to jump here.")
        feature(
          "bubble.left.and.text.bubble.right", .orange, "Sessions",
          "Claude Code and Codex conversations, and the processes each one started.")
        feature(
          "checkmark.shield", .green, "Review",
          "Leftover helpers and duplicates. Nothing stops without a confirmation.")
      }

      Divider().padding(.vertical, 18)

      VStack(spacing: 10) {
        choice(
          "Open Bollard at login",
          Binding(get: { store.launchAtLogin }, set: { store.setLoginItem($0) })
        ).disabled(store.loginPending)
        choice("Notify me when servers start or stop", $store.notify)
        choice("Global shortcut \(Hotkey.description)", $store.hotkeyEnabled)
      }

      HStack {
        Button("Copy Claude Code MCP Setup") { store.copyMCPSetup() }
          .buttonStyle(.link).font(.system(size: 12))
          .help("Lets Claude Code find free ports, wait for servers and hand you previews")
        Spacer()
        Button("Get Started") { store.finishWelcome() }
          .keyboardShortcut(.defaultAction).controlSize(.large).buttonStyle(.borderedProminent)
      }
      .padding(.top, 22)

      Text("Bollard reads processes on this Mac only. No account, no telemetry.")
        .font(.system(size: 11)).foregroundStyle(.tertiary).padding(.top, 12)
    }
    .padding(26)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear { store.readLoginItem() }
  }

  private func choice(_ title: String, _ isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) {
      Text(title).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
    }
    .toggleStyle(.switch).controlSize(.small)
  }

  private func feature(_ symbol: String, _ tint: Color, _ title: String, _ detail: String)
    -> some View
  {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
        .frame(width: 30, height: 30).background(tint.opacity(0.14), in: .rect(cornerRadius: 8))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.system(size: 13, weight: .semibold))
        Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

extension Store {
  func copyMCPSetup() {
    copy(
      "claude mcp add -s user bollard -- \(shellQuote(Bundle.main.executablePath ?? "bollard")) --mcp",
      note: "MCP command copied. Paste it in a terminal.")
  }
}
