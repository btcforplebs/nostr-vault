import SwiftUI

/// The Meme button's sheet: pick a picture (Imgflip's top 100 templates, or
/// a GIF from the GIF search), then write on it in `MemeEditorView`. Hands
/// back the finished PNG, or an animated GIF for a GIF.
struct MemePickerSheet: View {
    var onAttach: (MemeExport) -> Void

    enum Scope: String, CaseIterable, Identifiable {
        case templates = "Templates"
        case gifs = "GIFs"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var scope: Scope = .templates
    @State private var query = ""
    @State private var templates: [MemeTemplate] = []
    @State private var templatesError: String?
    @State private var isLoading = false
    @State private var gifResults: [MemeTemplate] = []
    @State private var gifQuery = ""
    @State private var gifError: String?
    @State private var gifTask: Task<Void, Never>?
    @State private var path: [MemeTemplate] = []
    @FocusState private var searchFocused: Bool

    /// GIF search is the composer's own (nostr.build); off when this build
    /// has no nostr.build key, as the GIF button is.
    private var offersGifs: Bool { !GifSource.available.isEmpty }
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                searchField
                if offersGifs { scopePicker }
                content
            }
            .background(Color.platformSecondaryGroupedBackground)
            .navigationTitle("Make a Meme")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .navigationDestination(for: MemeTemplate.self) { template in
                MemeEditorView(template: template, onClose: { dismiss() }) { meme in
                    onAttach(meme)
                    dismiss()
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 680, minHeight: 520, idealHeight: 640)
        #endif
        .task { await loadTemplates() }
        .onDisappear { gifTask?.cancel() }
    }

    // MARK: - Search

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.appSystem(size: 14, weight: .semibold))
                .foregroundColor(searchFocused ? .accentText : .secondary)
            // Templates filter as you type (on the device); GIFs search on
            // return only, like the GIF picker.
            TextField(scope == .templates ? "Filter the top 100 templates" : "Search GIFs, then press return",
                      text: $query)
                .textFieldStyle(.plain)
                .font(.appSystem(size: 15))
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { if scope == .gifs { searchGifs() } }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.platformTertiaryGroupedBackground)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(searchFocused ? Color.havenPurple.opacity(0.6) : Color.platformSeparator,
                                  lineWidth: searchFocused ? 1.5 : 0.8))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var scopePicker: some View {
        Picker("Search", selection: $scope) {
            ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .onChange(of: scope) { _, newScope in
            if newScope == .gifs, !trimmed.isEmpty, trimmed != gifQuery { searchGifs() }
        }
    }

    // MARK: - Grid

    @ViewBuilder
    private var content: some View {
        switch scope {
        case .templates:
            if let templatesError {
                MemeMessage(icon: "wifi.exclamationmark", text: templatesError) {
                    Button("Try Again") { Task { await loadTemplates() } }
                        .buttonStyle(.borderedProminent)
                        .tint(.havenPurple)
                }
            } else if isLoading && templates.isEmpty {
                ProgressView().controlSize(.large).tint(.havenPurple)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading templates")
            } else {
                let shown = ImgflipTemplates.filter(templates, query: trimmed)
                if shown.isEmpty {
                    MemeMessage(icon: "magnifyingglass", text: "No template called \u{201C}\(trimmed)\u{201D} in the top 100. Try GIFs, or another word.")
                } else {
                    grid(shown, credit: "Templates from Imgflip's top 100")
                }
            }
        case .gifs:
            if let gifError {
                MemeMessage(icon: "exclamationmark.triangle", text: gifError)
            } else if gifTask != nil && gifResults.isEmpty {
                ProgressView().controlSize(.large).tint(.havenPurple)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Searching")
            } else if gifResults.isEmpty {
                MemeMessage(icon: "film",
                            text: gifQuery.isEmpty ? "Search for a GIF. It stays animated, and you choose when each line of text shows."
                                                   : "No GIFs found for \u{201C}\(gifQuery)\u{201D}")
            } else {
                grid(gifResults, credit: "GIFs from nostr.build")
            }
        }
    }

    private func grid(_ items: [MemeTemplate], credit: String) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 10)], spacing: 10) {
                ForEach(items) { item in
                    NavigationLink(value: item) {
                        MemeTemplateCell(template: item)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            Text(credit)
                .font(.appCaption2)
                .foregroundColor(.secondary)
                .padding(.vertical, 14)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Loading

    private func loadTemplates() async {
        guard templates.isEmpty, !isLoading else { return }
        isLoading = true
        templatesError = nil
        do {
            templates = try await ImgflipTemplates.top100()
        } catch {
            templatesError = ImgflipTemplates.FetchError.unavailable.errorDescription
        }
        isLoading = false
    }

    private func searchGifs() {
        let text = trimmed
        guard !text.isEmpty else { return }
        gifTask?.cancel()
        gifQuery = text
        gifError = nil
        gifResults = []
        gifTask = Task {
            do {
                let found = try await NostrBuildGifService.search(text, page: 0)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    gifResults = found.map(MemeTemplate.init(gif:))
                    gifTask = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    gifError = error.localizedDescription
                    gifTask = nil
                }
            }
        }
    }
}

/// One picture in the grid: square, with the template's name under it.
private struct MemeTemplateCell: View {
    let template: MemeTemplate

    var body: some View {
        VStack(spacing: 6) {
            Color.platformTertiaryGroupedBackground
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    AsyncImage(url: template.thumbnailURL) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else if phase.error != nil {
                            Image(systemName: "photo").foregroundColor(.secondary)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.platformSeparator, lineWidth: 0.8))
            Text(template.name)
                .font(.appSystem(size: 11, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(template.name)
        .accessibilityAddTraits(.isButton)
    }
}
