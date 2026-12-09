import CrowsnestKit
import SwiftUI

/// Global quick-jump palette (⌘K) across resource kinds, namespaces, contexts, loaded objects and actions.
struct CommandPaletteView: View {
    @Environment(ClusterModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var isSearchFocused: Bool

    struct Entry: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let category: String
        let symbol: String
        let action: @MainActor () -> Void
    }

    private var entries: [Entry] {
        var list: [Entry] = []

        // Navigation pages
        list.append(Entry(id: "nav:overview", title: "Cluster Overview", subtitle: "Nodes, pods, capacity & metrics", category: "Navigate", symbol: "gauge.with.dots.needle.50percent") {
            model.sidebarSelection = .overview
        })
        list.append(Entry(id: "nav:portforwards", title: "Port Forwards", subtitle: "\(model.portForwards.count) active", category: "Navigate", symbol: "arrow.left.arrow.right") {
            model.sidebarSelection = .portForwards
        })
        list.append(Entry(id: "nav:helm-charts", title: "Helm Charts", subtitle: "Browse chart repositories", category: "Navigate", symbol: "books.vertical") {
            model.sidebarSelection = .helmCharts
        })
        list.append(Entry(id: "nav:helm-releases", title: "Helm Releases", subtitle: "Installed Helm releases", category: "Navigate", symbol: "shippingbox") {
            model.sidebarSelection = .helmReleases
        })

        // Extension pages
        for ext in Extensions.registered {
            for page in ext.pages {
                list.append(Entry(id: "ext:\(page.id)", title: page.title, subtitle: ext.sidebarSection, category: ext.sidebarSection, symbol: page.symbol) {
                    model.sidebarSelection = .extensionPage(page.id)
                })
            }
        }

        // Resource kinds
        for kind in model.allKinds {
            let sub = kind.group.isEmpty ? kind.category.rawValue : "\(kind.category.rawValue) · \(kind.group)"
            list.append(Entry(id: "kind:\(kind.id)", title: kind.title, subtitle: sub, category: "Resources", symbol: kind.symbol) {
                model.sidebarSelection = .kind(kind.id)
            })
        }

        // Currently loaded objects (for fast jump)
        if let kind = model.selectedKind {
            for obj in model.objects.prefix(200) {
                let ns = obj.namespace.map { "\($0)/" } ?? ""
                list.append(Entry(id: "obj:\(obj.id)", title: obj.name, subtitle: "\(kind.kind) · \(ns)\(obj.name)", category: "Objects", symbol: kind.symbol) {
                    model.selectedObjectID = obj.id
                })
            }
        }

        // Namespaces
        list.append(Entry(id: "ns:*", title: "All Namespaces", subtitle: "Clear namespace filter", category: "Namespaces", symbol: "square.stack.3d.up") {
            model.namespace = nil
        })
        for ns in model.namespaces {
            list.append(Entry(id: "ns:\(ns)", title: ns, subtitle: "Switch namespace filter", category: "Namespaces", symbol: "square.stack.3d.up") {
                model.namespace = ns
            })
        }

        // Cluster contexts
        for ctx in model.kubeconfig?.contextNames ?? [] {
            list.append(Entry(id: "ctx:\(ctx)", title: ctx, subtitle: ctx == model.contextName ? "Current context" : "Switch cluster context", category: "Clusters", symbol: "server.rack") {
                Task { await model.selectContext(ctx) }
            })
        }

        // Quick actions
        list.append(Entry(id: "act:new", title: "New Resource", subtitle: "Open YAML editor with an empty manifest", category: "Actions", symbol: "plus.square") {
            model.newResourceTab()
        })
        list.append(Entry(id: "act:dock", title: model.isEditorVisible ? "Hide Editor Dock" : "Show Editor Dock", subtitle: "Toggle bottom editor & terminal dock", category: "Actions", symbol: "rectangle.bottomthird.inset.filled") {
            model.isEditorVisible.toggle()
        })
        list.append(Entry(id: "act:refresh", title: "Refresh Cluster View", subtitle: "Reload namespaces, metrics and current list", category: "Actions", symbol: "arrow.clockwise") {
            model.metrics.sampleNow()
            Task {
                await model.refreshNamespaces()
                await model.reload()
            }
        })

        return list
    }

    private var filtered: [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Array(entries.prefix(40)) }
        let terms = q.split(separator: " ").map(String.init)
        return entries.filter { entry in
            let haystack = "\(entry.title) \(entry.subtitle) \(entry.category)".lowercased()
            return terms.allSatisfy { haystack.contains($0) }
        }
        .sorted { lhs, rhs in
            let lPrefix = lhs.title.lowercased().hasPrefix(q)
            let rPrefix = rhs.title.lowercased().hasPrefix(q)
            if lPrefix != rPrefix { return lPrefix }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        .prefix(50)
        .map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.title3)
                TextField("Jump to resource, namespace, cluster or action…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isSearchFocused)
                    .onSubmit { runSelected() }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
                Button("Close") { dismiss() }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .foregroundStyle(.secondary)
            }
            .padding(14)

            Divider()

            if filtered.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, entry in
                                Button {
                                    execute(entry)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: entry.symbol)
                                            .frame(width: 20)
                                            .foregroundStyle(index == selectedIndex ? Color.accentColor : .secondary)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(entry.title).font(.body.weight(.medium))
                                            Text(entry.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        Text(entry.category)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(.quaternary, in: Capsule())
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(index == selectedIndex ? Color.accentColor.opacity(0.14) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(entry.id)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: selectedIndex) { _, newValue in
                        if filtered.indices.contains(newValue) {
                            proxy.scrollTo(filtered[newValue].id, anchor: .center)
                        }
                    }
                }
            }

            Divider()
            HStack {
                Text("↑↓ Navigate · ↵ Open · Esc Close")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(filtered.count) results")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .frame(minWidth: 540, minHeight: 380, maxHeight: 500)
        .onAppear {
            selectedIndex = 0
            isSearchFocused = true
        }
        .onChange(of: query) { selectedIndex = 0 }
        .onKeyPress(.downArrow) {
            if !filtered.isEmpty { selectedIndex = min(selectedIndex + 1, filtered.count - 1) }
            return .handled
        }
        .onKeyPress(.upArrow) {
            selectedIndex = max(selectedIndex - 1, 0)
            return .handled
        }
    }

    private func runSelected() {
        guard filtered.indices.contains(selectedIndex) else { return }
        execute(filtered[selectedIndex])
    }

    private func execute(_ entry: Entry) {
        dismiss()
        entry.action()
    }
}
