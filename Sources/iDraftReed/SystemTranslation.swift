import AppKit
import Combine
import SwiftUI
import Translation

@available(macOS 15.0, *)
extension MarkdownTextView {
    @objc func translateSelection(_ sender: Any?) {
        guard let text = selectedSource, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        translationHost?.removeFromSuperview()
        let host = NSHostingView(rootView: SelectionTranslation(text: text, presentation: TranslationPresentation()) { [weak self] in
            self?.translationHost?.removeFromSuperview()
            self?.translationHost = nil
        })
        host.frame = NSRect(origin: contextPoint, size: NSSize(width: 1, height: 1))
        addSubview(host)
        translationHost = host
    }
}

@available(macOS 15.0, *)
private struct SelectionTranslation: View {
    let text: String
    @ObservedObject var presentation: TranslationPresentation
    let onDismiss: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationPresentation(isPresented: $presentation.isShowing, text: text)
            .onAppear { presentation.isShowing = true }
            .onChange(of: presentation.isShowing) { _, showing in
                if !showing { onDismiss() }
            }
    }
}

@MainActor
private final class TranslationPresentation: ObservableObject {
    @Published var isShowing = false
}
