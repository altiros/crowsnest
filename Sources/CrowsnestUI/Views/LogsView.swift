import CrowsnestKit
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Pod and multi-pod workload logs with container selection, tail, follow, previous, ANSI colors, regex filter and export.
struct LogsView: View {
    @Environment(ClusterModel.self) private var model
    let object: KubeObject
    let kind: ResourceKind

    @State private var pods: [KubeObject] = []
    @State private var selectedPodName: String = Self.allPodsToken
    @State private var container: String = ""
    @State private var tailLines: Int = 500
    @State private var follow = true
    @State private var previous = false
    @State private var timestamps = false
    @State private var filter = ""
    @State private var useRegex = false
    @State private var regexError: String?
    @State private var lines: [String] = []
    @State private var rendered = NSAttributedString()
    @State private var plainVisible = ""
    @State private var error: String?
    @State private var isStreaming = false
    @State private var showExporter = false

    private static let allPodsToken = "__all__"
    private static let maxLines = 20_000

    private var isWorkload: Bool { kind != .pods }

    private var activePods: [KubeObject] {
        if !isWorkload { return [object] }
        if selectedPodName == Self.allPodsToken { return pods }
        return pods.filter { $0.name == selectedPodName }
    }

    private var isMultiPod: Bool { isWorkload && activePods.count > 1 }

    private var availableContainers: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for pod in activePods {
            for c in PodStatus.containerNames(of: pod) where seen.insert(c).inserted {
                result.append(c)
            }
        }
        return result
    }

    private struct RequestKey: Hashable {
        var podSelection: String
        var podCount: Int
        var container: String
        var tail: Int
        var follow: Bool
        var previous: Bool
        var timestamps: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.caption)
                    .padding(6)
            }
            if let regexError {
                Label("Invalid regex: \(regexError)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
            }
            AttributedCodeTextView(attributedText: rendered, scrollToEnd: follow)
        }
        .task(id: object.id) {
            await loadTargetPods()
        }
        .onChange(of: filter) { render() }
        .onChange(of: useRegex) { render() }
        .task(id: RequestKey(
            podSelection: selectedPodName,
            podCount: pods.count,
            container: container,
            tail: tailLines,
            follow: follow,
            previous: previous,
            timestamps: timestamps
        )) {
            await loadLogs()
        }
        #if !os(macOS)
        .fileExporter(
            isPresented: $showExporter,
            document: PlainLogDocument(text: ANSIParser.strip(plainVisible)),
            contentType: .plainText,
            defaultFilename: "\(object.name).log"
        ) { _ in }
        #endif
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack {
                if isWorkload {
                    Picker("Pod", selection: $selectedPodName) {
                        Text("All Pods (\(pods.count))").tag(Self.allPodsToken)
                        Divider()
                        ForEach(pods) { pod in
                            Text(pod.name).tag(pod.name)
                        }
                    }
                    .frame(maxWidth: 240)
                }
                Picker("Container", selection: $container) {
                    if isMultiPod {
                        Text("Default").tag("")
                    }
                    ForEach(availableContainers, id: \.self) { Text($0).tag($0) }
                }
                .frame(maxWidth: 200)
                Picker("Lines", selection: $tailLines) {
                    Text("100").tag(100)
                    Text("500").tag(500)
                    Text("2000").tag(2000)
                    Text("10000").tag(10000)
                }
                .frame(maxWidth: 120)
                Spacer()
                if isStreaming {
                    ProgressView().controlSize(.small)
                }
            }
            HStack {
                Toggle("Follow", isOn: $follow)
                #if os(macOS)
                Toggle("Previous Container", isOn: $previous)
                #else
                Toggle("Previous", isOn: $previous)
                #endif
                Toggle("Timestamps", isOn: $timestamps)
                Spacer()
                TextField(useRegex ? "Regex filter" : "Filter", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
                Toggle(".*", isOn: $useRegex)
                    .help("Use regular expression")
                    .toggleStyle(.button)
                Button("Copy", systemImage: "doc.on.doc") {
                    Pasteboard.copy(ANSIParser.strip(plainVisible))
                    model.toast = "Logs copied"
                }
                .labelStyle(.iconOnly)
                .help("Copy logs")
                Button("Export", systemImage: "square.and.arrow.up") { exportLogs() }
                    .labelStyle(.iconOnly)
                    .help("Export logs to file")
            }
            #if os(macOS)
            .toggleStyle(.checkbox)
            #else
            .toggleStyle(.button)
            #endif
        }
        .controlSize(.small)
        .padding(8)
    }

    private func loadTargetPods() async {
        if !isWorkload {
            pods = [object]
            selectedPodName = object.name
            if container.isEmpty {
                container = PodStatus.containerNames(of: object, includeInit: false).first ?? ""
            }
            return
        }
        guard let client = model.client, let selector = WorkloadInfo.selector(of: object) else {
            pods = []
            error = "Could not determine pod selector for \(object.kind)."
            return
        }
        do {
            let found = try await client.pods(matching: selector, namespace: object.namespace)
                .sorted { $0.name < $1.name }
            pods = found
            selectedPodName = Self.allPodsToken
            if container.isEmpty, let first = found.first {
                container = PodStatus.containerNames(of: first, includeInit: false).first ?? ""
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadLogs() async {
        guard let client = model.client else { return }
        let targets = activePods
        guard !targets.isEmpty else { return }

        error = nil
        lines = []
        render()

        let prefixWithPod = isMultiPod
        let effectiveTail = isMultiPod ? max(20, tailLines / targets.count) : tailLines

        if follow && !previous {
            isStreaming = true
            defer { isStreaming = false }
            await withTaskGroup(of: Void.self) { group in
                for pod in targets {
                    guard let ns = pod.namespace else { continue }
                    let podContainer = containerFor(pod)
                    guard !podContainer.isEmpty else { continue }
                    let opts = KubeClient.LogOptions(container: podContainer, tailLines: effectiveTail, previous: false, timestamps: timestamps)
                    group.addTask {
                        do {
                            for try await batch in client.followLogs(pod: pod.name, namespace: ns, options: opts) {
                                let formatted = prefixWithPod ? batch.map { "[\(pod.name)] \($0)" } : batch
                                await MainActor.run { append(formatted) }
                            }
                        } catch {
                            await MainActor.run { self.error = error.localizedDescription }
                        }
                    }
                }
            }
        } else {
            var collected: [String] = []
            for pod in targets {
                guard let ns = pod.namespace else { continue }
                let podContainer = containerFor(pod)
                guard !podContainer.isEmpty else { continue }
                let opts = KubeClient.LogOptions(container: podContainer, tailLines: effectiveTail, previous: previous, timestamps: timestamps)
                do {
                    let log = try await client.logs(pod: pod.name, namespace: ns, options: opts)
                    var split = log.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                    if split.last == "" { split.removeLast() }
                    collected.append(contentsOf: prefixWithPod ? split.map { "[\(pod.name)] \($0)" } : split)
                } catch {
                    self.error = error.localizedDescription
                }
            }
            append(collected)
        }
    }

    private func containerFor(_ pod: KubeObject) -> String {
        let names = PodStatus.containerNames(of: pod)
        if !container.isEmpty && names.contains(container) { return container }
        return PodStatus.containerNames(of: pod, includeInit: false).first ?? names.first ?? ""
    }

    private func append(_ batch: [String]) {
        lines.append(contentsOf: batch)
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
        render()
    }

    private func render() {
        let query = filter.trimmingCharacters(in: .whitespaces)
        regexError = nil
        let visible: [String]
        if query.isEmpty {
            visible = lines
        } else if useRegex {
            do {
                let regex = try NSRegularExpression(pattern: query, options: [.caseInsensitive])
                visible = lines.filter { line in
                    let stripped = ANSIParser.strip(line)
                    return regex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)) != nil
                }
            } catch {
                regexError = error.localizedDescription
                visible = lines
            }
        } else {
            visible = lines.filter { ANSIParser.strip($0).localizedCaseInsensitiveContains(query) }
        }
        plainVisible = visible.joined(separator: "\n")
        rendered = ANSIParser.render(plainVisible, highlightQuery: regexError == nil ? query : "", useRegex: useRegex, colorizePodPrefixes: isMultiPod)
    }

    private func exportLogs() {
        let content = ANSIParser.strip(plainVisible)
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(object.name).log"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                model.toast = "Exported \(url.lastPathComponent)"
            } catch {
                model.alertMessage = error.localizedDescription
            }
        }
        #else
        showExporter = true
        #endif
    }
}

private struct PlainLogDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
