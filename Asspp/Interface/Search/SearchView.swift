//
//  SearchView.swift
//  Asspp
//
//  Created by 秋星桥 on 2024/7/11.
//

import ApplePackage
import Kingfisher
import SwiftUI

/// Lets menu commands ask the search field to take focus. SearchView consumes
/// the request on its next appearance, or immediately if already visible, and
/// clears it — so the one-shot survives the view being recreated when the user
/// switches sidebar sections.
@MainActor
@Observable
final class SearchFieldFocus {
    static let shared = SearchFieldFocus()
    var pending = false
    func requestFocus() {
        pending = true
    }
}

struct SearchView: View {
    @AppStorage("searchKey") var searchKey = ""
    @AppStorage("searchRegion") var searchRegion = "US"
    @FocusState var searchKeyFocused
    @State private var searchFocus = SearchFieldFocus.shared
    @State private var searchType = EntityType.iPhone

    private struct SearchInput: Equatable {
        let term: String
        let region: String
        let entityType: EntityType
    }

    private struct SearchRequest {
        let id = UUID()
        let input: SearchInput
    }

    private var searchInput: SearchInput {
        SearchInput(term: searchKey.trimmingCharacters(in: .whitespacesAndNewlines),
                    region: searchRegion, entityType: searchType)
    }

    @State private var request: SearchRequest?
    @State private var searchTask: Task<Void, Never>?
    private var searching: Bool { searchTask != nil }
    let regionKeys = Array(ApplePackage.Configuration.storeFrontValues.keys.sorted())

    @State private var searchError: String?
    @State private var searchResult: [AppStore.AppPackage] = []

    @State private var navigationPath = NavigationPath()
    @State private var vm = AppStore.this
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    var possibleRegion: Set<String> {
        vm.possibleRegions
    }

    var body: some View {
        #if os(iOS)
            NavigationStack(path: $navigationPath) {
                if #available(iOS 26.0, *) {
                    modernContent
                } else {
                    legacyContent
                }
            }
        #else
            NavigationStack(path: $navigationPath) {
                legacyContent
            }
        #endif
    }

    var searchTypePicker: some View {
        Picker(selection: $searchType) {
            ForEach(EntityType.allCases) { type in
                Text(type.rawValue).tag(type)
            }
        } label: {
            Label("Type", systemImage: searchType.iconName)
        }
    }

    var possibleRegionKeys: [String] {
        regionKeys.filter { possibleRegion.contains($0) }
    }

    func searchRegionView() -> some View {
        Menu {
            if !possibleRegionKeys.isEmpty {
                buildPickView(
                    for: possibleRegionKeys,
                ) {
                    Label("Available Regions", systemImage: "checkmark.seal")
                }
                .pickerStyle(.inline)

                buildPickView(
                    for: regionKeys,
                ) {
                    Label("All Regions", systemImage: "globe")
                }
                .pickerStyle(.menu)
            } else {
                buildPickView(
                    for: regionKeys,
                ) {}
                    .pickerStyle(.inline)
            }
        } label: {
            Label(searchRegion, systemImage: "globe")
        }
    }

    @ToolbarContentBuilder
    var tools: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Menu {
                searchTypePicker
                    .labelsHidden()
                    .pickerStyle(.inline)
            } label: {
                Label("Type", systemImage: searchType.iconName)
            }
            .menuIndicator(.hidden)
        }

        ToolbarItem(placement: .automatic) {
            searchRegionView()
                .menuIndicator(.hidden)
        }
    }

    var content: some View {
        Form {
            if request?.input == searchInput, let searchError {
                Section {
                    Text(searchError)
                        .foregroundStyle(.red)
                }
            }
            if let input = request?.input, input == searchInput, searching || !searchResult.isEmpty {
                Section(searching ? "Searching..." : "\(searchResult.count) Results") {
                    ForEach(searchResult, id: \.software.id) { item in
                        NavigationLink(value: ProductDestination(archive: item, region: input.region)) {
                            ArchivePreviewView(archive: item)
                        }
                    }
                    .transition(.opacity)
                }
                .transition(.opacity)
            }
        }
        .formStyle(.grouped)
        .animation(.spring, value: searchError)
        .navigationDestination(for: ProductDestination.self) { dest in
            ProductView(archive: dest.archive, region: dest.region, navigationPath: $navigationPath)
        }
        .navigationDestination(for: PackageManifest.self) { manifest in
            PackageView(pkg: manifest)
        }
        .animation(.spring, value: searchResult)
        .onAppear { consumePendingFocus() }
        .onChange(of: searchInput) { _, input in
            // A submit can arrive in the same update as the last edit.
            if request?.input != input { resetSearch() }
        }
        .onDisappear {
            if searching { resetSearch() }
        }
        .onChange(of: searchFocus.pending) { _, isPending in
            if isPending {
                consumePendingFocus()
            }
        }
    }

    /// Focuses the search field if a focus request is pending (e.g. after the
    /// ⌘F menu command on macOS), then clears the request.
    private func consumePendingFocus() {
        guard searchFocus.pending else { return }
        searchFocus.pending = false
        // Defer so the search field exists when focus is assigned, whether the
        // view was already visible or is appearing for the first time.
        DispatchQueue.main.async { searchKeyFocused = true }
    }

    func buildPickView(for keys: [String], @ViewBuilder label: () -> some View) -> some View {
        Picker(selection: $searchRegion) {
            ForEach(keys, id: \.self) { key in
                Text("\(key) - \(ApplePackage.Configuration.storeFrontValues[key] ?? String(localized: "Unknown"))")
                    .tag(key)
            }
        } label: {
            label()
        }
    }

    private func resetSearch() {
        searchTask?.cancel()
        searchTask = nil
        request = nil
        searchResult = []
        searchError = nil
    }

    private func isCurrent(_ submitted: SearchRequest) -> Bool {
        !Task.isCancelled && request?.id == submitted.id && searchInput == submitted.input
    }

    private func search() {
        searchKeyFocused = false
        resetSearch()
        let input = searchInput
        guard !input.term.isEmpty else { return }
        let submitted = SearchRequest(input: input)
        request = submitted
        searchTask = Task { @MainActor in
            defer {
                if request?.id == submitted.id { searchTask = nil }
            }
            guard isCurrent(submitted) else { return }
            do {
                var result = try await ApplePackage.Searcher.search(
                    term: input.term,
                    countryCode: input.region,
                    limit: 32,
                    entityType: input.entityType,
                )
                guard isCurrent(submitted) else { return }
                if let app = try? await ApplePackage.Lookup.lookup(
                    bundleID: input.term,
                    countryCode: input.region,
                    entityType: input.entityType,
                ) {
                    result.insert(app, at: 0)
                }
                guard isCurrent(submitted) else { return }
                var seen = Set<Int64>()
                searchResult = result.filter { seen.insert($0.id).inserted }
                    .map { AppStore.AppPackage(software: $0, entityType: input.entityType) }
                logger.info("Search completed with \(searchResult.count) results")
            } catch {
                guard isCurrent(submitted) else { return }
                logger.error("Search failed")
                searchError = error.localizedDescription
            }
        }
    }
}

struct ProductDestination: Hashable {
    let archive: AppStore.AppPackage
    let region: String
}

extension SearchView {
    var legacyContent: some View {
        content
            .searchable(text: $searchKey, prompt: "Keyword") {}
        #if os(macOS)
            .searchFocused($searchKeyFocused)
        #endif
            .onSubmit(of: .search) { search() }
            .navigationTitle("Search - \(searchRegion.uppercased())")
            .toolbar { tools }
    }
}

// MARK: - Liquid Glass

#if os(iOS)
    @available(iOS 26.0, *)
    extension SearchView {
        var modernContent: some View {
            content
                .searchable(text: $searchKey, placement: searchablePlacement, prompt: "Keyword")
                .onSubmit(of: .search) { search() }
                .toolbarVisibility(navigationBarVisibility, for: .navigationBar)
                .navigationTitle(Text("Search - \(searchRegion.uppercased())"))
                .toolbar {
                    if navigationBarVisibility != .hidden {
                        tools
                    }
                }
                .safeAreaBar(edge: .top) {
                    if navigationBarVisibility == .hidden {
                        HStack {
                            Menu {
                                searchTypePicker
                            } label: {
                                Label(searchType.rawValue, systemImage: searchType.iconName)
                            }
                            .buttonStyle(.glass)

                            Spacer()

                            searchRegionView()
                                .buttonStyle(.glass)
                        }
                        .padding([.bottom, .horizontal])
                    }
                }
                .animation(.spring, value: searchResult)
                .animation(.spring, value: searching)
        }

        var navigationBarVisibility: Visibility {
            switch horizontalSizeClass {
            case .compact:
                .hidden
            default:
                .automatic
            }
        }

        var searchablePlacement: SearchFieldPlacement {
            switch horizontalSizeClass {
            case .compact:
                .automatic
            default:
                .toolbar
            }
        }
    }
#endif

extension ApplePackage.EntityType {
    var iconName: String {
        switch self {
        case .iPhone:
            "iphone"
        case .iPad:
            "ipad"
        case .appleTV:
            "appletv"
        }
    }
}
