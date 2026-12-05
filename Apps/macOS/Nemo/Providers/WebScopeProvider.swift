import SwiftUI
import NemoCore

/// The `w` scope: default-engine search with live suggestions, `!bangs`, and other engines.
@MainActor
final class WebScopeProvider: ScopeProvider {
    let scope = SearchScope.web
    private let service = WebSearchService.shared

    /// Instant sections, plus optional suggestions and API results requests that fill in between `head` and `tail`.
    private struct Plan {
        var head: [ResultSection] = []
        var tail: [ResultSection] = []
        var suggest: (source: SuggestionSource, query: String, item: (String) -> SearchItem)?
        /// Query for the Results section; set only for plain (non-bang) searches.
        var resultsQuery: String?
        /// Suggestions shown at most; fewer when results are on, so they stay in view.
        var suggestionLimit = SuggestionSource.maxResults

        func sections(_ suggestions: [String] = [], _ results: [WebResult] = []) -> [ResultSection] {
            var sections = head
            if let suggest, !suggestions.isEmpty {
                sections.append(ResultSection("Suggestions", items: suggestions.prefix(suggestionLimit).map(suggest.item)))
            }
            if !results.isEmpty {
                sections.append(ResultSection("Results", items: results.map(\.searchItem)))
            }
            return sections + tail
        }
    }

    /// Results shown so far, so the detail pane can show their snippets.
    private var shownResults: [String: WebResult] = [:]

    func search(_ query: String) async -> [ResultSection] {
        plan(for: query).sections()
    }

    func searchUpdates(_ query: String) -> AsyncStream<[ResultSection]> {
        var plan = plan(for: query)
        let service = service
        let suggest = Preferences.webSuggestions ? plan.suggest : nil
        let provider = plan.resultsQuery == nil ? nil : service.resultsProvider
        if provider != nil { plan.suggestionLimit = 3 }
        return AsyncStream { continuation in
            let state = UpdateState(
                suggestions: suggest.flatMap { service.cachedSuggestions($0.source, query: $0.query) },
                results: provider.flatMap { service.cachedResults($0, query: plan.resultsQuery ?? "") }
            )
            let publish = { @MainActor [weak self] in
                self?.remember(state.results ?? [])
                continuation.yield(plan.sections(state.suggestions ?? [], state.results ?? []))
            }
            publish()
            var tasks: [Task<Void, Never>] = []
            if let suggest, state.suggestions == nil {
                tasks.append(Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                    let fetched = await service.suggestions(suggest.source, query: suggest.query)
                    guard !Task.isCancelled, !fetched.isEmpty else { return }
                    state.suggestions = fetched
                    publish()
                })
            }
            if let provider, let resultsQuery = plan.resultsQuery, state.results == nil {
                tasks.append(Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    let fetched = await service.results(provider, query: resultsQuery)
                    guard !Task.isCancelled, !fetched.isEmpty else { return }
                    state.results = fetched
                    publish()
                })
            }
            guard !tasks.isEmpty else {
                continuation.finish()
                return
            }
            let pending = tasks
            let waiter = Task { @MainActor in
                for task in pending { await task.value }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                for task in pending { task.cancel() }
                waiter.cancel()
            }
        }
    }

    @MainActor
    private final class UpdateState {
        var suggestions: [String]?
        var results: [WebResult]?

        init(suggestions: [String]?, results: [WebResult]?) {
            self.suggestions = suggestions
            self.results = results
        }
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        guard let result = shownResults[item.stableKey] else { return nil }
        return AnyView(WebResultDetailView(result: result))
    }

    private func remember(_ results: [WebResult]) {
        if shownResults.count > 300 { shownResults.removeAll() }
        for result in results { shownResults[result.searchItem.stableKey] = result }
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        if item.stableKey.hasPrefix("web.bang.pick.") { return "Use \(item.accessory ?? "Bang")" }
        return item.stableKey.hasPrefix(WebResult.keyPrefix) ? "Open in Browser" : nil
    }

    private func plan(for query: String) -> Plan {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let catalog = service.catalog
        let engine = Preferences.webSearchEngine
        var plan = Plan()
        guard !trimmed.isEmpty else {
            let bangs = catalog.matching("", usage: service.usage)
            plan.head = [ResultSection("Search with a !bang", items: bangs.map { $0.pickerItem() })]
            return plan
        }

        switch catalog.parse(query) {
        case .active(let bang, let bangQuery):
            if bangQuery.isEmpty {
                plan.head = [ResultSection(bang.name, items: [bang.homepageItem])]
            } else {
                plan.head = [ResultSection("Search", items: [bang.searchItem(for: bangQuery)])]
                plan.suggest = (bang.suggestions ?? engine.suggestions, bangQuery, bang.suggestionItem)
            }
        case .selecting(let prefix, let rest):
            let matches = catalog.matching(prefix, usage: service.usage)
            if !rest.isEmpty, !prefix.isEmpty {
                let exact = catalog.bang(named: prefix) ?? (matches.isEmpty ? WebBang.duckDuckGo(prefix) : nil)
                if let exact {
                    plan.head.append(ResultSection("Search", items: [exact.searchItem(for: rest)]))
                }
            }
            plan.head.append(ResultSection("Bangs", items: matches.map { $0.pickerItem(rest: rest) }))
        case .none:
            var items: [SearchItem] = []
            if let url = WebSearch.url(from: trimmed) {
                items.append(Self.openURLItem(url, title: trimmed))
            }
            items.append(engine.searchItem(for: trimmed))
            plan.head = [ResultSection("Search", items: items)]
            plan.suggest = (engine.suggestions, trimmed, engine.suggestionItem)
            plan.resultsQuery = trimmed
            let others = WebSearchEngine.builtIn.filter { $0 != engine }.map { $0.searchItem(for: trimmed) }
            plan.tail = [ResultSection("Other Engines", items: others)]
        }
        return plan
    }

    static func openURLItem(_ url: URL, title: String) -> SearchItem {
        SearchItem(stableKey: "web.open", title: "Open \(title)", subtype: .openURL, target: .url(url.absoluteString), symbolName: "safari")
    }
}

/// Title, address and snippet of a web result.
private struct WebResultDetailView: View {
    let result: WebResult

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(result.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                Text(result.url)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                if !result.snippet.isEmpty {
                    Divider()
                    Text(result.snippet)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }
}
