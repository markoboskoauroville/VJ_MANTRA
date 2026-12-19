// Browser.swift: favourites and history of the visualizations (Marko, 19.12.2026 19:05: "yes, you can build favorites,
// history, that's a good idea"). VJ3.
//   FAVOURITES: a star on each name (the dropdown and the search), a Favourites filter, kept between starts (UserDefaults,
//               by name, so a new preset pack keeps them), in the API.
//   HISTORY:    the last 50 played, newest first, a History filter; the back / forward arrows in the bar walk it (walking does
//               not add to it; playing something new from the middle starts again at the top, as a browser does).
// Folders: not asked.
import Foundation

enum BrowseFilter: String, CaseIterable { case all = "All", favourites = "Favourites", history = "History" }

final class Library: ObservableObject {
    static let shared = Library()
    @Published private(set) var favourites: Set<String>
    /// newest first, at most 50
    @Published private(set) var history: [String]
    /// where the arrows stand in the history (0 = the newest)
    @Published private(set) var pos = 0
    private var walking: String?
    static let max = 50

    init() {
        let d = UserDefaults.standard
        favourites = Set(d.stringArray(forKey: "favourites") ?? [])
        history = d.stringArray(forKey: "history") ?? []
    }

    func isFavourite(_ name: String) -> Bool { favourites.contains(name) }
    func setFavourite(_ name: String, _ on: Bool) {
        guard !name.isEmpty else { return }
        if on { favourites.insert(name) } else { favourites.remove(name) }
        UserDefaults.standard.set(Array(favourites).sorted(), forKey: "favourites")
    }
    func toggleFavourite(_ name: String) { setFavourite(name, !isFavourite(name)) }

    /// every preset load comes here (Stage.readPreset)
    func played(_ name: String) {
        guard !name.isEmpty else { return }
        if let w = walking, w == name { walking = nil; return }   // an arrow step: the history stays as it is
        walking = nil
        if history.first == name { pos = 0; return }
        history.removeAll { $0 == name }
        history.insert(name, at: 0)
        if history.count > Library.max { history.removeLast(history.count - Library.max) }
        pos = 0
        UserDefaults.standard.set(history, forKey: "history")
    }
    var canBack: Bool { pos + 1 < history.count }
    var canForward: Bool { pos > 0 }
    /// back = older (-1), forward = newer (+1)
    @discardableResult func walk(_ d: Int) -> String? {
        let p = pos + (d < 0 ? 1 : -1)
        guard history.indices.contains(p) else { return nil }
        pos = p
        let name = history[p]
        walking = name
        Stage.shared.preset(name, blend: 1.5)
        return name
    }

    /// the names a filter shows, as (index into Stage.names, name); History in its own order (newest first)
    func list(_ f: BrowseFilter) -> [(offset: Int, element: String)] {
        let names = Stage.shared.names
        switch f {
        case .all: return Array(names.enumerated())
        case .favourites: return names.enumerated().filter { favourites.contains($0.element) }.map { (offset: $0.offset, element: $0.element) }
        case .history:
            var ix: [String: Int] = [:]
            for (i, n) in names.enumerated() where ix[n] == nil { ix[n] = i }
            return history.compactMap { n -> (offset: Int, element: String)? in ix[n].map { (offset: $0, element: n) } }
        }
    }

    var json: [String: Any] {
        ["favourites": Array(favourites).sorted(), "history": history, "history_pos": pos, "can_back": canBack, "can_forward": canForward]
    }
}
