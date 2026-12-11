import SwiftUI

/// "Analýza disku": what takes up the space in a folder or on a volume, as a treemap and a list.
/// Click selects, double-click (or Return in the list) opens a folder, ⌘↑ goes up.
struct DiskUsageView: View {
    @ObservedObject private var model = DiskUsageModel.shared
    @StateObject private var hover = TreemapHover()
    @Environment(\.openWindow) private var openWindow
    @State private var trashCandidate: UsageNode?
    @State private var trashError: String?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            switch model.phase {
            case .idle: intro
            case .scanning: scanning
            case .done: results
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .confirmationDialog(trashTitle, isPresented: Binding(get: { trashCandidate != nil }, set: { if !$0 { trashCandidate = nil } }),
                            titleVisibility: .visible) {
            Button("Přesunout do Koše", role: .destructive) {
                if let node = trashCandidate { trashError = model.moveToTrash(node) }
                trashCandidate = nil
            }
            Button("Zrušit", role: .cancel) { trashCandidate = nil }
        } message: {
            Text("Místo se uvolní až po vysypání Koše.")
        }
        .alert("Položku se nepodařilo přesunout do Koše", isPresented: Binding(get: { trashError != nil }, set: { if !$0 { trashError = nil } })) {
            Button("OK") { trashError = nil }
        } message: {
            Text(trashError ?? "")
        }
    }

    private var trashTitle: String {
        guard let n = trashCandidate else { return "" }
        return String(localized: "Přesunout „\(n.displayName)“ (\(Fmt.bytes(n.size))) do Koše?")
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.grid.3x3.square").font(.system(size: 24)).foregroundStyle(Metric.disk.color)
            VStack(alignment: .leading, spacing: 1) {
                Text("Analýza disku").font(.title3.weight(.semibold))
                Text(summary).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer()
            TargetMenu(model: model)
                .disabled(model.phase == .scanning)
            if model.phase == .scanning {
                Button("Zastavit") { model.cancel() }
            } else {
                Button(model.phase == .done ? "Znovu analyzovat" : "Analyzovat") { model.scan() }
                    .keyboardShortcut("r", modifiers: .command)
            }
            Button {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "cleanup")
            } label: {
                Label("Úklid disku…", systemImage: "sparkles")
            }
            .help("Průvodce, který najde cache a mezivýsledky buildů, jež se dají bezpečně smazat")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var summary: String {
        switch model.phase {
        case .idle:
            return model.target.url.path
        case .scanning:
            return String(localized: "Analyzuji \(model.target.title)…")
        case .done:
            guard let root = model.root else { return "" }
            return String(localized: "\(root.displayName): \(Fmt.bytes(root.size)) · \(root.fileCount) souborů · \(Self.seconds(model.duration))")
        }
    }

    private static func seconds(_ t: TimeInterval) -> String {
        t < 10 ? String(format: "%.1f s", t) : "\(Int(t.rounded())) s"
    }

    // MARK: Phases

    private var intro: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "square.grid.3x3.square").font(.system(size: 56)).foregroundStyle(Metric.disk.color)
            Text("Co zabírá místo na disku?").font(.title2.weight(.semibold))
            Text("Analýza projde vybranou složku nebo svazek a ukáže obsah jako stromovou mapu: čím větší obdélník, tím víc místa. Barva říká, o jaký druh souboru jde.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 520)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TargetMenu(model: model)
                    .fixedSize()
                Button("Analyzovat") { model.scan() }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            if let failure = model.failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if !DiskUsageModel.hasFullDiskAccess {
                fullDiskAccessNote
                    .frame(maxWidth: 520)
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fullDiskAccessNote: some View {
        GroupBox {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield").font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Bez plného přístupu k disku se macOS může ptát na přístup ke složkám (Dokumenty, Stahování, data jiných aplikací) a některé složky zůstanou nepřečtené.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Otevřít nastavení Plného přístupu k disku…") { DiskUsageModel.openFullDiskAccessSettings() }
                        .buttonStyle(.link)
                }
            }
            .padding(4)
        }
    }

    private var scanning: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text("Prohledáno \(model.scannedFiles) souborů · \(Fmt.bytes(model.scannedBytes))")
                .font(.headline).monospacedDigit()
            Text(model.currentPath)
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 560)
            Button("Zastavit") { model.cancel() }
                .padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var results: some View {
        if let focus = model.focus {
            VStack(spacing: 0) {
                Breadcrumbs(model: model, focus: focus)
                Divider()
                HSplitView {
                    TreemapView(model: model, hover: hover, focus: focus, trash: { trashCandidate = $0 })
                        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    UsageList(model: model, focus: focus, trash: { trashCandidate = $0 })
                        .frame(minWidth: 260, idealWidth: 320, maxWidth: 480)
                }
                Divider()
                InfoBar(model: model, hover: hover, focus: focus)
            }
        }
    }
}

// MARK: - Target

private struct TargetMenu: View {
    @ObservedObject var model: DiskUsageModel

    var body: some View {
        Menu {
            Button { model.target = .home } label: { Label(UsageTarget.home.title, systemImage: "house") }
            Section("Svazky") {
                ForEach(UsageTarget.volumes) { v in
                    Button { model.target = v } label: { Label(v.title, systemImage: v.symbol) }
                }
            }
            Divider()
            Button("Vybrat složku…") { chooseFolder() }
        } label: {
            Label(model.target.title, systemImage: model.target.symbol)
        }
        .help(model.target.url.path)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Analyzovat")
        panel.message = String(localized: "Složka nebo svazek, jehož obsah se má analyzovat")
        panel.directoryURL = model.target.url
        if panel.runModal() == .OK, let url = panel.url { model.scan(.folder(url)) }
    }
}

// MARK: - Breadcrumbs

private struct Breadcrumbs: View {
    @ObservedObject var model: DiskUsageModel
    var focus: UsageNode

    var body: some View {
        HStack(spacing: 4) {
            Button { model.zoomOut() } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless)
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(focus.parent == nil)
                .help("O úroveň výš (⌘↑)")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(focus.ancestry.enumerated()), id: \.element.id) { i, n in
                        if i > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                        Button {
                            model.focus = n
                            model.selection = nil
                        } label: {
                            HStack(spacing: 4) {
                                if i == 0 { Image(systemName: model.target.symbol) }
                                Text(n.displayName).lineLimit(1)
                            }
                            .font(n === focus ? .callout.weight(.semibold) : .callout)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(n === focus ? .primary : .secondary)
                    }
                }
            }
            Spacer()
            Text(Fmt.bytes(focus.size)).font(.callout.weight(.semibold)).monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - Treemap

/// The tile under the pointer. Separate from the model, so moving the mouse redraws only the highlight.
final class TreemapHover: ObservableObject {
    @Published var node: UsageNode?
}

struct TreemapTile {
    var node: UsageNode
    var rect: CGRect
    var depth: Int
    /// A folder showing its content inside, under a header with its name.
    var isContainer: Bool
}

enum TreemapLayout {
    static let headerHeight: CGFloat = 16
    static let maxDepth = 8

    /// Tiles of `focus`'s content; a container comes before the tiles inside it.
    static func tiles(for focus: UsageNode, in rect: CGRect) -> [TreemapTile] {
        var tiles: [TreemapTile] = []
        add(focus.children, in: rect, depth: 0, to: &tiles)
        return tiles
    }

    private static func add(_ nodes: [UsageNode], in rect: CGRect, depth: Int, to tiles: inout [TreemapTile]) {
        for (node, r) in squarify(nodes, in: rect) where r.width >= 2 && r.height >= 2 {
            let open = node.isFolder && !node.children.isEmpty && depth < maxDepth
                && r.width > 60 && r.height > headerHeight + 28
            tiles.append(TreemapTile(node: node, rect: r, depth: depth, isContainer: open))
            if open {
                let inner = CGRect(x: r.minX + 2, y: r.minY + headerHeight, width: r.width - 4, height: r.height - headerHeight - 2)
                add(node.children, in: inner, depth: depth + 1, to: &tiles)
            }
        }
    }

    /// Squarified treemap (Bruls, Huizing, van Wijk): rows of tiles kept as close to squares as possible.
    /// `nodes` must be sorted largest first.
    static func squarify(_ nodes: [UsageNode], in rect: CGRect) -> [(UsageNode, CGRect)] {
        let items = nodes.filter { $0.size > 0 }
        let total = items.reduce(0.0) { $0 + Double($1.size) }
        guard total > 0, rect.width > 0, rect.height > 0 else { return [] }
        let scale = Double(rect.width * rect.height) / total
        let areas = items.map { Double($0.size) * scale }

        var result: [(UsageNode, CGRect)] = []
        result.reserveCapacity(items.count)
        var free = rect
        var i = 0
        while i < items.count {
            let side = Double(min(free.width, free.height))
            guard side > 0.5 else { break }
            // Grow the row while it makes its worst aspect ratio better.
            var end = i + 1
            var sum = areas[i]
            var worst = worstRatio(sum: sum, largest: areas[i], smallest: areas[i], side: side)
            while end < items.count {
                let s = sum + areas[end]
                let w = worstRatio(sum: s, largest: areas[i], smallest: areas[end], side: side)
                if w > worst { break }
                sum = s
                worst = w
                end += 1
            }
            // Lay the row along the shorter side, then cut it off the free space.
            if free.width >= free.height {
                let w = CGFloat(sum / Double(free.height))
                var y = free.minY
                for k in i..<end {
                    let h = CGFloat(areas[k]) / w
                    result.append((items[k], CGRect(x: free.minX, y: y, width: w, height: h)))
                    y += h
                }
                free = CGRect(x: free.minX + w, y: free.minY, width: max(free.width - w, 0), height: free.height)
            } else {
                let h = CGFloat(sum / Double(free.width))
                var x = free.minX
                for k in i..<end {
                    let w = CGFloat(areas[k]) / h
                    result.append((items[k], CGRect(x: x, y: free.minY, width: w, height: h)))
                    x += w
                }
                free = CGRect(x: free.minX, y: free.minY + h, width: free.width, height: max(free.height - h, 0))
            }
            i = end
        }
        return result
    }

    private static func worstRatio(sum: Double, largest: Double, smallest: Double, side: Double) -> Double {
        let s2 = sum * sum, w2 = side * side
        return max(w2 * largest / s2, s2 / (w2 * smallest))
    }

    /// The deepest tile under `point`.
    static func hit(_ tiles: [TreemapTile], at point: CGPoint) -> TreemapTile? {
        tiles.last { $0.rect.contains(point) }
    }
}

private struct TreemapView: View {
    @ObservedObject var model: DiskUsageModel
    @ObservedObject var hover: TreemapHover
    var focus: UsageNode
    var trash: (UsageNode) -> Void

    @State private var tiles: [TreemapTile] = []
    @State private var layoutID = 0
    @State private var layoutKey: LayoutKey?

    private struct LayoutKey: Equatable {
        var focus: ObjectIdentifier
        var size: CGSize
        var revision: Int
    }

    var body: some View {
        GeometryReader { geo in
            let key = LayoutKey(focus: ObjectIdentifier(focus), size: geo.size, revision: model.revision)
            ZStack(alignment: .topLeading) {
                TreemapCanvas(tiles: tiles, layoutID: layoutID).equatable()
                highlight
            }
            .contentShape(Rectangle())
            .onAppear { relayout(key) }
            .onChange(of: key) { _, k in relayout(k) }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let p):
                    let n = TreemapLayout.hit(tiles, at: p)?.node
                    if n !== hover.node { hover.node = n }
                case .ended:
                    hover.node = nil
                }
            }
            .onTapGesture(count: 2, coordinateSpace: .local) { p in
                if let t = TreemapLayout.hit(tiles, at: p) { model.zoom(into: t.node) }
            }
            .onTapGesture(count: 1, coordinateSpace: .local) { p in
                model.selection = TreemapLayout.hit(tiles, at: p)?.node
            }
            .contextMenu { NodeMenu(model: model, node: hover.node, trash: trash) }
        }
        .padding(6)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func relayout(_ key: LayoutKey) {
        guard key != layoutKey else { return }
        layoutKey = key
        tiles = TreemapLayout.tiles(for: focus, in: CGRect(origin: .zero, size: key.size))
        layoutID += 1
    }

    /// Outlines of the hovered and the selected tile.
    private var highlight: some View {
        Canvas { ctx, _ in
            if let s = model.selection, let t = tiles.last(where: { $0.node === s }) {
                let path = Path(roundedRect: t.rect.insetBy(dx: 1, dy: 1), cornerRadius: 3)
                ctx.stroke(path, with: .color(.white), lineWidth: 3)
                ctx.stroke(path, with: .color(.accentColor), lineWidth: 2)
            }
            if let h = hover.node, let t = tiles.last(where: { $0.node === h }) {
                ctx.fill(Path(roundedRect: t.rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2), with: .color(.white.opacity(0.18)))
                ctx.stroke(Path(roundedRect: t.rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2), with: .color(.white.opacity(0.9)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The tiles themselves. Equatable on the layout, so hovering doesn't redraw thousands of tiles.
private struct TreemapCanvas: View, Equatable {
    var tiles: [TreemapTile]
    var layoutID: Int

    static func == (a: Self, b: Self) -> Bool { a.layoutID == b.layoutID }

    var body: some View {
        Canvas { ctx, _ in
            for t in tiles { draw(t, in: &ctx) }
        }
    }

    private func draw(_ t: TreemapTile, in ctx: inout GraphicsContext) {
        let r = t.rect.insetBy(dx: 0.5, dy: 0.5)
        guard r.width > 0.5, r.height > 0.5 else { return }
        let path = Path(roundedRect: r, cornerRadius: min(2, r.width / 4, r.height / 4))
        if t.isContainer {
            let base = Color(nsColor: UsageKind.folder.color)
            ctx.fill(path, with: .color(base.opacity(0.55 + 0.12 * Double(t.depth))))
            let header = CGRect(x: r.minX + 4, y: r.minY + 1, width: r.width - 8, height: TreemapLayout.headerHeight - 2)
            label(t.node.displayName, Fmt.bytes(t.node.size), in: header, single: true, ctx: &ctx)
            return
        }
        // A folder too small to open is colored by what takes the most space inside it.
        let color = t.node.kind.color
        // Cushion: lighter top-left, darker bottom-right, so neighbouring tiles of one color stay apart.
        ctx.fill(path, with: .linearGradient(
            Gradient(colors: [Color(nsColor: color.blended(withFraction: 0.28, of: .white) ?? color),
                              Color(nsColor: color.blended(withFraction: 0.22, of: .black) ?? color)]),
            startPoint: CGPoint(x: r.minX, y: r.minY), endPoint: CGPoint(x: r.maxX, y: r.maxY)))
        if r.width > 54, r.height > 30 {
            label(t.node.displayName, Fmt.bytes(t.node.size), in: r.insetBy(dx: 4, dy: 3), single: false, ctx: &ctx)
        } else if r.width > 54, r.height > 15 {
            label(t.node.displayName, nil, in: r.insetBy(dx: 4, dy: 1), single: true, ctx: &ctx)
        }
    }

    private func label(_ name: String, _ size: String?, in rect: CGRect, single: Bool, ctx: inout GraphicsContext) {
        ctx.drawLayer { layer in
            layer.clip(to: Path(rect))
            let shadow = GraphicsContext.Filter.shadow(color: .black.opacity(0.45), radius: 1, x: 0, y: 0.5)
            layer.addFilter(shadow)
            if single {
                let sizeText = Text(verbatim: size.map { "  " + $0 } ?? "").font(.system(size: 10))
                let text = Text("\(Text(verbatim: name).font(.system(size: 10.5, weight: .semibold)))\(sizeText)")
                layer.draw(text.foregroundColor(.white), at: CGPoint(x: rect.minX, y: rect.midY), anchor: .leading)
            } else {
                layer.draw(Text(verbatim: name).font(.system(size: 11, weight: .semibold)).foregroundColor(.white),
                           at: CGPoint(x: rect.minX, y: rect.minY), anchor: .topLeading)
                if let size {
                    layer.draw(Text(verbatim: size).font(.system(size: 10)).monospacedDigit().foregroundColor(.white.opacity(0.9)),
                               at: CGPoint(x: rect.minX, y: rect.minY + 14), anchor: .topLeading)
                }
            }
        }
    }
}

// MARK: - List

private struct UsageList: View {
    @ObservedObject var model: DiskUsageModel
    var focus: UsageNode
    var trash: (UsageNode) -> Void

    var body: some View {
        List(focus.children, selection: selection) { n in
            UsageRow(node: n, total: focus.size)
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: ObjectIdentifier.self) { ids in
            NodeMenu(model: model, node: node(ids.first), trash: trash)
        } primaryAction: { ids in
            if let n = node(ids.first) { model.zoom(into: n) }
        }
        .id(ObjectIdentifier(focus)) // new folder: start at the top
    }

    private var selection: Binding<ObjectIdentifier?> {
        Binding(get: { model.selection.map(ObjectIdentifier.init) },
                set: { id in model.selection = node(id) })
    }

    private func node(_ id: ObjectIdentifier?) -> UsageNode? {
        guard let id else { return nil }
        return focus.children.first { ObjectIdentifier($0) == id }
    }
}

private struct UsageRow: View {
    var node: UsageNode
    var total: UInt64

    var body: some View {
        let fraction = total > 0 ? Double(node.size) / Double(total) : 0
        HStack(spacing: 8) {
            NodeIcon(node: node).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(node.displayName).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Fmt.bytes(node.size)).font(.callout.weight(.medium)).monospacedDigit()
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.15))
                        Capsule().fill(Color(nsColor: node.kind.color))
                            .frame(width: max(2, g.size.width * fraction))
                    }
                }
                .frame(height: 4)
            }
            Text(Fmt.percent(fraction)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .frame(width: 34, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .help(node.isItem ? node.url.path : node.displayName)
    }
}

private struct NodeIcon: View {
    var node: UsageNode

    var body: some View {
        switch node.role {
        case .smallFiles: Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
        case .unscanned: Image(systemName: "lock.fill").foregroundStyle(.secondary)
        default: Image(nsImage: NSWorkspace.shared.icon(forFile: node.url.path)).resizable()
        }
    }
}

/// Context menu for a tile or a list row.
private struct NodeMenu: View {
    @ObservedObject var model: DiskUsageModel
    var node: UsageNode?
    var trash: (UsageNode) -> Void

    var body: some View {
        if let node {
            if node.isFolder, !node.children.isEmpty {
                Button("Otevřít v mapě") { model.zoom(into: node) }
            }
            Button("Zobrazit ve Finderu") { model.reveal(node) }
            if node.isItem {
                Button("Otevřít") { model.open(node) }
                Button("Kopírovat cestu") { model.copyPath(node) }
            }
            if model.canTrash(node) {
                Divider()
                Button("Přesunout do Koše…", role: .destructive) { trash(node) }
            }
        }
    }
}

// MARK: - Info bar

private struct InfoBar: View {
    @ObservedObject var model: DiskUsageModel
    @ObservedObject var hover: TreemapHover
    var focus: UsageNode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            details
            HStack(spacing: 12) {
                ForEach(UsageKind.legend) { k in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: k.color)).frame(width: 10, height: 10)
                        Text(k.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.unreadable > 0 {
                    Button {
                        DiskUsageModel.openFullDiskAccessSettings()
                    } label: {
                        Label(String(localized: "\(model.unreadable) složek nešlo přečíst"), systemImage: "lock")
                            .font(.caption)
                    }
                    .buttonStyle(.link)
                    .help("Složky chráněné soukromím macOS nebo bez oprávnění. Plný přístup k disku v Nastavení systému je zpřístupní.")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var details: some View {
        if let n = hover.node ?? model.selection {
            HStack(spacing: 8) {
                NodeIcon(node: n).frame(width: 16, height: 16)
                Text(n.isItem ? n.url.path : n.displayName)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(detail(n)).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.callout)
        } else {
            Text("Klepnutím vyberete, dvojitým klepnutím otevřete složku.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func detail(_ n: UsageNode) -> String {
        let share = Fmt.percent(focus.size > 0 ? Double(n.size) / Double(focus.size) : 0)
        switch n.role {
        case .folder: return String(localized: "\(Fmt.bytes(n.size)) · \(n.fileCount) souborů · \(share)")
        case .file: return "\(n.kind.title) · \(Fmt.bytes(n.size)) · \(share)"
        case .smallFiles, .unscanned: return "\(Fmt.bytes(n.size)) · \(share)"
        }
    }
}
