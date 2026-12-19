import Foundation

struct OrcaProject: Identifiable {
    let name: String
    let chats: [OrcaChat]
    var id: String { name }
}

/// Keep slots for projects on offline machines and for projects hidden by search.
struct OrcaProjectOrder {
    private(set) var names: [String] = []

    init(saved: [String]) {
        var seen = Set<String>()
        names = saved.filter { seen.insert($0).inserted }
    }

    mutating func include(_ projects: Set<String>) {
        let new = projects.subtracting(names)
        names.append(contentsOf: new.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    mutating func reorder(_ visible: [String]) {
        let moved = Set(visible)
        guard moved.count == visible.count, moved.isSubset(of: names) else { return }
        var replacements = visible.makeIterator()
        for index in names.indices where moved.contains(names[index]) {
            if let name = replacements.next() { names[index] = name }
        }
    }

    func groups(for chats: [OrcaChat]) -> [OrcaProject] {
        let grouped = Dictionary(grouping: chats, by: \.project)
        return names.compactMap { name in
            grouped[name].map { OrcaProject(name: name, chats: $0) }
        }
    }
}
