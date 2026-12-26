import SwiftUI

/// What a document's window contains.
struct ContentView: View {
    @ObservedObject var document: MarkdownDocument
    @ObservedObject var find: FindController
    @ObservedObject var config: ConfigStore
    /// Called when the page has rendered and is ready to be seen.
    let onReady: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let problem = config.problem {
                NoticeBar(text: problem.message) {
                    Button("Reveal") { config.revealInFinder() }
                    Button("Retry") { config.retry() }
                }
            }
            if let reason = document.staleReason {
                NoticeBar(text: "Showing the last version that could be read. \(reason)") {
                    Button("Retry") { document.reload() }
                }
            }
            ZStack(alignment: .topTrailing) {
                WebView(page: document.page,
                        document: document,
                        style: PageStyle(fontSize: config.fontSize,
                                         fontFamily: config.fontFamily,
                                         pageWidth: config.pageWidth),
                        forcedAppearance: config.theme.appearanceName,
                        findController: find,
                        onReady: onReady)
                    .frame(minWidth: 640, minHeight: 480)

                if find.isVisible {
                    FindBar(controller: find)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .animation(.easeOut(duration: 0.12), value: find.isVisible)
    }
}

// MARK: - Notices

/// A strip above the document for something the user should know about.
private struct NoticeBar<Buttons: View>: View {
    let text: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            // No fixed size: that would make the window grow to fit the text.
            Text(text)
                .lineLimit(2)
                .help(text)
                .frame(maxWidth: .infinity, alignment: .leading)
            buttons
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - Find

/// Per-window state for the in-document Find UI. Owns the query and visibility
/// flag, and forwards the actual search to a `driver` closure that the
/// WebView's coordinator wires up to `WKWebView.find(_:configuration:)`.
final class FindController: ObservableObject {
    @Published var isVisible = false
    @Published var query = ""
    @Published var matchFound = true
    /// Bumped each time the user invokes ⌘F so the FindBar can re-focus its
    /// text field even when it was already on screen.
    @Published private(set) var focusRequest = 0

    private var driver: ((String, Bool) -> Void)?

    func show() {
        isVisible = true
        focusRequest &+= 1
    }

    func hide() { isVisible = false }

    func search() {
        guard !query.isEmpty else {
            matchFound = true
            return
        }
        driver?(query, false)
    }

    func findNext() {
        guard !query.isEmpty else { return }
        driver?(query, false)
    }

    func findPrevious() {
        guard !query.isEmpty else { return }
        driver?(query, true)
    }

    /// Wires the actual search backend (the WebView coordinator) into the
    /// controller. Called from `WebView.makeNSView` / `updateNSView`.
    func attach(_ driver: @escaping (String, Bool) -> Void) {
        self.driver = driver
    }
}

private struct FindBar: View {
    @ObservedObject var controller: FindController
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)

            TextField("Find", text: $controller.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .frame(minWidth: 200)
                .onSubmit { controller.findNext() }
                .onChange(of: controller.query) { _ in
                    controller.search()
                }

            if !controller.query.isEmpty && !controller.matchFound {
                Text("Not found")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Button(action: { controller.findPrevious() }) {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(controller.query.isEmpty)
            .help("Previous match (⇧⌘G)")

            Button(action: { controller.findNext() }) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(controller.query.isEmpty)
            .help("Next match (⌘G)")

            Button(action: { controller.hide() }) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.escape, modifiers: [])
            .help("Close (Esc)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.primary.opacity(0.12))
        )
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .padding(.top, 10)
        .padding(.trailing, 12)
        .onAppear { focused = true }
        .onChange(of: controller.focusRequest) { _ in
            focused = true
        }
    }
}
