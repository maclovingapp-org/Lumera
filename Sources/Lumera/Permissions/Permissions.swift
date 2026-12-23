import SwiftUI
import AppKit
import Photos
import LumeraKit

/// The only privacy permission Lumera may request: adding images to Photos (add-only),
/// when the user chooses “Save to Photos”. Importing from Photos uses the system picker,
/// which needs no permission.
enum LumeraPermission: String, CaseIterable, Identifiable {
    case photosAddOnly
    var id: String { rawValue }
    var systemName: String { String(localized: "Photos (Add Only)") }
    var feature: String { String(localized: "Save to Photos") }
    var why: String { String(localized: "macOS asks before any app adds images to your Photos library. Lumera needs this only to save the image you export into Photos.") }
    var minimumData: String { String(localized: "Lumera can add new images to your library. With add-only access it cannot see, read or change any existing photos or albums.") }
    var notAccessed: String { String(localized: "Your existing photos, albums, people, places and metadata are never accessed.") }
    var onDevice: String { String(localized: "Everything happens on this Mac. Lumera has no servers and sends nothing anywhere.") }
    var ifNotNow: String { String(localized: "If you choose Not Now, nothing is saved to Photos. You can still export files to any folder, share them, or try again later.") }
    var settingsURL: URL? { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") }
    var affectedFeatures: [String] { [String(localized: "File ▸ Save to Photos"), String(localized: "Export panel ▸ Save to Photos")] }

    var status: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .addOnly) }

    var statusText: String {
        if UserDefaults.standard.bool(forKey: "LumeraQAForceDenied") { return String(localized: "Denied (simulated for testing)") }
        switch status {
        case .notDetermined: return String(localized: "Not requested")
        case .authorized, .limited: return String(localized: "Allowed")
        case .denied: return String(localized: "Denied")
        case .restricted: return String(localized: "Restricted by the system or a profile")
        @unknown default: return String(localized: "Unknown")
        }
    }
}

/// Explainer → system prompt → result / recovery for saving to Photos.
struct PhotosPermissionFlow: View {
    @Bindable var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .explain
    @State private var showMore = false
    enum Phase { case explain, requesting, denied, saving, done }
    let permission = LumeraPermission.photosAddOnly

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch phase {
            case .explain, .requesting: PermissionExplainer(permission: permission, showMore: $showMore, busy: phase == .requesting, onContinue: request, onNotNow: { dismiss() })
            case .denied: PermissionRecovery(permission: permission, onCheckAgain: checkAgain, onContinueWithout: { dismiss() })
            case .saving: ProgressView("Saving to Photos…").padding(40)
            case .done: EmptyView()
            }
        }
        .padding(24)
        .frame(width: 520)
        .onAppear {
            // QA harness only (launch argument): show the recovery screen without touching system settings.
            if UserDefaults.standard.bool(forKey: "LumeraQAForceDenied") { phase = .denied; return }
            switch permission.status {
            case .authorized, .limited: save()
            case .denied, .restricted: phase = .denied
            default: phase = .explain
            }
        }
    }

    func request() {
        phase = .requesting
        // The system prompt appears only once; afterwards we show recovery instead of re-prompting.
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            Task { @MainActor in
                if status == .authorized || status == .limited { save() } else { phase = .denied }
            }
        }
    }

    func checkAgain() {
        switch permission.status {
        case .authorized, .limited: save()
        default: state.showToast(String(localized: "Photos access is still off."), symbol: "hand.raised", style: .warning)
        }
    }

    func save() {
        phase = .saving
        let snap = state.model.snapshot(freeze: true)
        Task {
            do {
                var o = ExportOptions(); o.format = ExportFormat.heic.isAvailable ? .heic : .jpeg; o.quality = 0.92; o.transparency = false; o.colorProfile = .displayP3
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LumeraPhotos-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let r = try await Exporter.export(snap, options: o, baseName: state.document?.displayName ?? "Lumera", directory: dir)
                guard let url = r.files.first else { throw LumeraError.renderFailed(detail: "") }
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
                }
                try? FileManager.default.removeItem(at: dir)
                state.showToast(String(localized: "Saved to Photos."), symbol: "photo.on.rectangle")
                dismiss()
            } catch {
                state.show(error: error, context: String(localized: "Save to Photos"))
                dismiss()
            }
        }
    }
}

/// Lumera-styled explanation shown before any system permission prompt.
struct PermissionExplainer: View {
    let permission: LumeraPermission
    @Binding var showMore: Bool
    var busy: Bool
    let onContinue: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "photo.badge.plus").font(.system(size: 30)).foregroundStyle(LM.spectrum)
                VStack(alignment: .leading) {
                    Text("Allow “\(permission.systemName)”?").font(.title3.weight(.semibold))
                    Text("For: \(permission.feature)").foregroundStyle(.secondary)
                }
            }
            row("questionmark.circle", String(localized: "Why"), permission.why)
            row("square.and.arrow.down", String(localized: "What Lumera can access"), permission.minimumData)
            row("eye.slash", String(localized: "What Lumera can’t access"), permission.notAccessed)
            row("desktopcomputer", String(localized: "Processing"), permission.onDevice)
            row("arrow.uturn.backward.circle", String(localized: "If you choose Not Now"), permission.ifNotNow)
            DisclosureGroup("Learn More", isExpanded: $showMore) {
                Text("macOS will show its own dialog next. You can change this at any time in System Settings ▸ Privacy & Security ▸ Photos. Lumera never asks repeatedly: if you decline, it shows how to turn access on later.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("Privacy: Lumera collects no analytics and uploads nothing. Your images stay on your Mac.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Not Now", action: onNotNow).keyboardShortcut(.cancelAction).accessibilityIdentifier("permissionNotNow")
                Button(action: onContinue) { if busy { ProgressView().controlSize(.small) } else { Text("Continue") } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy).accessibilityIdentifier("permissionContinue")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("permissionExplainer")
    }

    func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Recovery instructions after a permission was denied or restricted.
struct PermissionRecovery: View {
    let permission: LumeraPermission
    let onCheckAgain: () -> Void
    let onContinueWithout: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "hand.raised.fill").font(.system(size: 28)).foregroundStyle(.orange)
                VStack(alignment: .leading) {
                    Text("\(permission.systemName) is turned off").font(.title3.weight(.semibold))
                    Text("Status: \(permission.statusText)").foregroundStyle(.secondary)
                }
            }
            Text("To use \(permission.feature):").font(.callout.weight(.semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Open System Settings.")
                Text("2. Go to Privacy & Security.")
                Text("3. Select Photos.")
                Text("4. Enable Lumera (choose “Add Photos Only” or allow access).")
                Text("5. Return to Lumera and choose Check Again.")
            }.font(.callout)
            if permission.status == .restricted {
                Text("Access is restricted by this Mac’s configuration (for example Screen Time or a management profile) and may not be changeable.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Open System Settings") { if let u = permission.settingsURL { NSWorkspace.shared.open(u) } }.accessibilityIdentifier("openSystemSettings")
                Spacer()
                Button("Continue Without This Feature", action: onContinueWithout).accessibilityIdentifier("continueWithout")
                Button("Check Again", action: onCheckAgain).buttonStyle(.borderedProminent).accessibilityIdentifier("checkAgain")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("permissionRecovery")
    }
}
