import SwiftUI
import AppKit
import PhotosUI
import UniformTypeIdentifiers
import LumeraKit

/// Welcome window: create, open, recent documents with recovery, templates & mockups,
/// learning examples and autosave recovery.
struct WelcomeView: View {
    @State private var showNew = false
    @State private var query = ""
    @State private var category: DocumentTemplate.Category?
    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var recents: [URL] = []
    @State private var recoverable: [URL] = []
    @State private var thumbs: [String: NSImage] = [:]
    @State private var a11y = LumeraAccessibility.current

    var templates: [DocumentTemplate] {
        TemplateLibrary.all.filter { t in
            (category == nil || t.category == category) &&
            (query.isEmpty || t.name.localizedCaseInsensitiveContains(query) || t.summary.localizedCaseInsensitiveContains(query) || t.category.title.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 260)
            Divider()
            gallery
        }
        .environment(\.lumeraA11y, a11y)
        .frame(minWidth: 760, minHeight: 520)
        .sheet(isPresented: $showNew) { NewDocumentSheet() }
        .photosPicker(isPresented: $showPhotos, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in if let item { importPhoto(item) } }
        .onReceive(NotificationCenter.default.publisher(for: .lumeraShowNewDocument)) { _ in showNew = true }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
        .accessibilityIdentifier("welcomeView")
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lumera").font(.title.weight(.semibold))
                    Text("Version \(LumeraVersion.current.marketing)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 34)
            VStack(alignment: .leading, spacing: 4) {
                action("New Document…", "plus.rectangle", id: "welcomeNew") { showNew = true }
                action("Open…", "folder", id: "welcomeOpen") { NSDocumentController.shared.openDocument(nil) }
                action("New from Clipboard", "doc.on.clipboard", id: "welcomeClipboard") { AppActions.newFromClipboard() }
                action("New from Photos…", "photo.on.rectangle", id: "welcomePhotos") { showPhotos = true }
                action("Import Folder as Layers…", "folder.badge.plus", id: "welcomeFolder") { AppActions.newFromFolder() }
            }
            if !recoverable.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Recovered Documents", systemImage: "lifepreserver").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    ForEach(recoverable, id: \.self) { u in
                        Button { open(u) } label: { Text(u.deletingPathExtension().lastPathComponent).lineLimit(1) }.buttonStyle(.link)
                    }
                    Text("These unsaved documents were preserved after Lumera quit unexpectedly.").font(.caption2).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("recoverySection")
            }
            Text("Recent").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if recents.isEmpty { Text("Documents you open appear here.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(recents, id: \.self) { u in RecentRow(url: u, thumb: thumbs[u.path]) { open(u) } }
                }
            }
            Spacer(minLength: 0)
            Text("Everything stays on this Mac. No account, no analytics.").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18).padding(.bottom, 16)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    func action(_ title: LocalizedStringKey, _ symbol: String, id: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Label(title, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityIdentifier(id)
    }

    var gallery: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Start with a Template").font(.title2.weight(.semibold))
                Spacer()
                TextField("Search templates", text: $query).textFieldStyle(.roundedBorder).frame(width: 220).accessibilityIdentifier("templateSearch")
            }
            .padding(.horizontal, 22).padding(.top, 34).padding(.bottom, 10)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip(nil, String(localized: "All"))
                    ForEach(DocumentTemplate.Category.allCases) { chip($0, $0.title) }
                }.padding(.horizontal, 22)
            }
            .padding(.bottom, 10)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 18)], spacing: 18) {
                    ForEach(templates) { t in TemplateCard(template: t) }
                }
                .padding(22)
                if templates.isEmpty { Text("No templates match “\(query)”.").foregroundStyle(.secondary).padding() }
            }
            .accessibilityIdentifier("templateGrid")
        }
    }

    func chip(_ c: DocumentTemplate.Category?, _ title: String) -> some View {
        Button(title) { category = c }
            .buttonStyle(.bordered).controlSize(.small)
            .tint(category == c ? .accentColor : nil)
            .accessibilityAddTraits(category == c ? .isSelected : [])
    }

    func refresh() {
        recents = Array(NSDocumentController.shared.recentDocumentURLs.prefix(12))
        recoverable = RecentFiles.recoverableAutosaves
        for u in recents where thumbs[u.path] == nil && u.pathExtension == DocumentPackage.fileExtension {
            let url = u
            Task {
                let img = await Task.detached { () -> CGImage? in
                    let a = url.startAccessingSecurityScopedResource(); defer { if a { url.stopAccessingSecurityScopedResource() } }
                    return DocumentPackage.thumbnail(at: url)
                }.value
                if let img { thumbs[url.path] = NSImage(cgImage: img, size: NSSize(width: 44, height: 44)) }
            }
        }
    }

    func open(_ u: URL) {
        guard FileManager.default.fileExists(atPath: u.path) else { RecentFiles.handleMissing(u); refresh(); return }
        NSDocumentController.shared.openDocument(withContentsOf: u, display: true) { _, _, error in
            Task { @MainActor in if error == nil { AppDelegate.shared?.closeWelcome() } }
        }
    }

    func importPhoto(_ item: PhotosPickerItem) {
        Task {
            // The system Photos picker hands over only the chosen image; no library access is needed.
            guard let data = try? await item.loadTransferable(type: Data.self), let d = try? ImageCodec.decode(data: data) else {
                NSAlert.informational(String(localized: "The photo couldn’t be imported"), String(localized: "Try exporting it from Photos first."))
                return
            }
            AppActions.newDocument(from: d.image, name: String(localized: "Photo"))
            photoItem = nil
        }
    }
}

struct RecentRow: View {
    let url: URL
    let thumb: NSImage?
    let open: () -> Void
    var missing: Bool { !FileManager.default.fileExists(atPath: url.path) }
    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06))
                    if let thumb { Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit) }
                    else { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().padding(4) }
                }
                .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.deletingPathExtension().lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text(missing ? String(localized: "Missing — click to locate") : url.deletingLastPathComponent().lastPathComponent)
                        .font(.caption2).foregroundStyle(missing ? .orange : .secondary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(url.lastPathComponent)\(missing ? ", missing" : "")"))
    }
}

struct TemplateCard: View {
    let template: DocumentTemplate
    @State private var preview: NSImage?
    @State private var hovering = false
    var body: some View {
        Button { create() } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05))
                    if let preview { Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit).padding(8) }
                    else { ProgressView().controlSize(.small) }
                }
                .frame(height: 140)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(hovering ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: hovering ? 2 : 1))
                Text(template.name).font(.callout.weight(.medium)).lineLimit(1)
                Text("\(Int(template.size.width)) × \(Int(template.size.height)) · \(template.category.title)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(template.summary)
        .accessibilityLabel(Text("\(template.name) template, \(template.summary)"))
        .accessibilityIdentifier("template-\(template.id)")
        .task { await renderPreview() }
    }

    func create() {
        let m = template.makeDocument()
        LumeraDocumentController.open(model: m, name: template.name)
        AppDelegate.shared?.closeWelcome()
    }

    func renderPreview() async {
        if let cached = TemplatePreviewCache.images[template.id] { preview = cached; return }
        let m = template.makeDocument()
        let snap = m.snapshot()
        let cg = await Task.detached(priority: .utility) { ThumbnailCache.documentThumbnail(snap, maxSide: 360) }.value
        if let cg { let img = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2)); TemplatePreviewCache.images[template.id] = img; preview = img }
    }
}

@MainActor enum TemplatePreviewCache { static var images: [String: NSImage] = [:] }
