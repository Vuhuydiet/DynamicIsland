import SwiftUI

struct OrcaChatSidebar: View {
    @ObservedObject var store: OrcaChatStore
    @State private var search = ""

    var body: some View {
        let projects = store.projects(matching: search)
        VStack(alignment: .leading, spacing: 7) {
            searchBox
            refreshBar(count: projects.reduce(0) { $0 + $1.chats.count })
            if !store.unavailable.isEmpty {
                Label(store.unavailable.joined(separator: ", ") + " unavailable", systemImage: "wifi.slash")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
            if projects.isEmpty {
                Text("No matches").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(projects) { project in
                        projectRow(project)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    .onMove { source, destination in
                        var names = projects.map(\.name)
                        names.move(fromOffsets: source, toOffset: destination)
                        store.reorderProjects(names)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.all, 0, for: .scrollContent)
            }
            if store.truncated { Text("Orca returned a partial list.").font(.caption) }
        }
        .padding(11)
        .background(.primary.opacity(0.023))
    }

    private var searchBox: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search chats", text: $search).textFieldStyle(.plain)
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 9)
        .frame(height: 29)
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
    }

    private func refreshBar(count: Int) -> some View {
        HStack(spacing: 5) {
            Text("Chats").fontWeight(.semibold)
            Text("\(count)\(store.truncated ? "+" : "")")
            Spacer(minLength: 0)
            if store.refreshing {
                Text("Refreshing…")
            } else if let checked = store.lastChecked {
                Text(checked, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                    .help("Last manual refresh")
                    .accessibilityLabel("Last checked \(checked.formatted(date: .omitted, time: .standard))")
            }
            Button { store.refreshMachines() } label: {
                ZStack {
                    if store.refreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise").fontWeight(.semibold)
                    }
                }
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.refreshing)
            .accessibilityLabel("Refresh machines and chats")
            .help("Refresh machines, chats and this conversation")
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.leading, 5)
    }

    private func projectRow(_ project: OrcaProject) -> some View {
        let folded = search.isEmpty && store.collapsedProjects.contains(project.name)
        return VStack(spacing: 2) {
            HStack(spacing: 4) {
                Button {
                    store.toggleProject(project.name)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: search.isEmpty ? (folded ? "chevron.right" : "chevron.down") : "folder")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 13)
                            .foregroundStyle(.secondary)
                        Text(project.name)
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        if folded && project.chats.contains(where: { $0.status.needsInput }) {
                            Image(systemName: OrcaActivity.needsInput.symbol)
                                .foregroundStyle(.orange)
                                .accessibilityLabel("Needs input")
                        }
                        Text("\(project.chats.count)")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!search.isEmpty)
                .accessibilityLabel(search.isEmpty ? "\(folded ? "Expand" : "Collapse") project \(project.name)" : project.name)
                .accessibilityValue("\(project.chats.count) chats")
                .help(project.name)
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .frame(width: 21, height: 26)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Reorder \(project.name)")
                    .help("Drag to reorder projects")
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.leading, 3)
            if !folded {
                ForEach(project.chats) { chat in chatRow(chat) }
            }
        }
        .padding(.bottom, 3)
    }

    private func chatRow(_ chat: OrcaChat) -> some View {
        let selected = store.selection == chat.id
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button {
            store.select(chat.id)
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: chat.status.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(chat.status.tint)
                    .accessibilityLabel(chat.status.label)
                    .frame(width: 13, height: 15)
                VStack(alignment: .leading, spacing: 4) {
                    Text(chat.name)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        if chat.machine != OrcaEnvironment.local.name || chat.environment != .local {
                            Label(chat.machine, systemImage: "network")
                                .labelStyle(.titleAndIcon)
                                .foregroundStyle(OrcaPalette.accent)
                        } else {
                            Text(chat.agentName)
                        }
                        Spacer(minLength: 0)
                        if let updated = chat.updatedAt {
                            Text(Date(timeIntervalSince1970: updated / 1000),
                                 format: .relative(presentation: .named, unitsStyle: .narrow))
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? OrcaPalette.accent.opacity(0.13) : Color.clear, in: shape)
            .overlay(shape.strokeBorder(selected ? OrcaPalette.accent.opacity(0.22) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(chat.machine) · \(chat.name) · \(chat.status.label)")
    }
}
