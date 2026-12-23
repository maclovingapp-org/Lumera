# Lumera Permissions and Privacy

Lumera asks for nothing at first launch. It requests exactly one privacy permission (Photos,
add-only), and only when you choose Save to Photos. Lumera explains the request first and never
repeats the system prompt.

## Entitlements (complete list)

These are declared in `project.yml` (XcodeGen writes `Config/*.entitlements`) and were verified on
the signed build with `codesign -d --entitlements -`.

| Entitlement | Why |
|---|---|
| `com.apple.security.app-sandbox` | Lumera runs in the App Sandbox. |
| `com.apple.security.files.user-selected.read-write` | Read and write the files you choose in Open, Save and Export, or drag onto Lumera. |
| `com.apple.security.files.bookmarks.app-scope` | Remember linked (not embedded) placed files so a document can reopen them later. |
| `com.apple.security.personal-information.photos-library` | Needed by PhotoKit to add an exported image to Photos after you allow it. |
| `com.apple.security.network.client` | Update checks and downloads from macloving.app (Sparkle, through MaclovingKit). Nothing else uses the network. |
| `com.apple.security.temporary-exception.mach-lookup.global-name` (`…-spks`, `…-spki`) | Sparkle's installer and status services, which a sandboxed app needs to install an update. |

The Quick Look and Thumbnail extensions have only `com.apple.security.app-sandbox`; the system
grants them read access to the file being previewed.

Lumera has none of these: network server, camera, microphone, location, contacts,
calendars, reminders, Apple Events or automation, accessibility control, screen recording, or
full-disk access. Release builds don't carry `get-task-allow`.

## Info.plist privacy strings

| Key | Text |
|---|---|
| `NSPhotoLibraryAddUsageDescription` | "Lumera saves the images you export to your Photos library only when you choose Save to Photos. Lumera cannot read your existing photos with this permission." |

No other usage descriptions are declared, because no other protected resource is used.

## What needs no permission

| Feature | How it works |
|---|---|
| New from Photos | Uses the system Photos picker, which runs out of process. Lumera receives only the photos you pick and gets no library access. |
| Open, Save, Export, Import Folder, Place | Access comes from the system Open and Save panels, or from files you drag onto Lumera. |
| Share | The system share menu with files Lumera has just exported. |
| Services ("New Lumera Document from Image") | The system passes the image on the pasteboard. |
| Select Subject, Remove Background, Enhance, Straighten, Super Resolution, Remove Object, shape generation | All run on this Mac through Vision, Core Image, MetalFX, Foundation Models and Lumera's own code. Nothing is uploaded, and no account or API key is involved. |

## The Photos add-only flow

1. **Save to Photos** (File menu or Export panel) opens Lumera's **explainer** before any system
   prompt. It states the permission, the feature that needs it, why, the minimum data involved
   ("can add new images; cannot see, read or change existing photos"), that processing is local,
   and what happens after Not Now. "Learn More" expands further detail.
2. **Continue** calls `PHPhotoLibrary.requestAuthorization(for: .addOnly)`. macOS shows its prompt
   at most once; Lumera doesn't call it again after a decision.
3. **Allowed** exports a HEIC (or JPEG) copy to a private temporary folder, adds it with
   `PHAssetCreationRequest`, then deletes the temporary file.
4. **Denied or restricted** opens the **recovery screen** instead of the system prompt. It shows
   the current status and the steps to change it in System Settings ▸ Privacy & Security ▸ Photos,
   with buttons for Open System Settings, Continue Without This Feature and Check Again. Check Again
   only re-reads the status; it never prompts.
5. **Not Now** closes the flow. Export to files, Share and every other feature keep working.

Settings ▸ Permissions & Privacy lists this permission, its current status, the features that
use it, and a link to System Settings.

## Verification

| Check | Result |
|---|---|
| First launch shows no system prompt | Verified in visual QA (`01-welcome-1.png`); the UI test `testFirstLaunchShowsWelcomeWithoutPermissionPrompts` is written but not yet run (see Verification.md). |
| Explainer appears before any prompt | `22-permission-1.png`; UI test `testSaveToPhotosShowsExplainerBeforeAnySystemPrompt` is written. |
| Denied recovery screen | `23-permissionDenied-1.png`. Rendered with the launch argument `-LumeraQAForceDenied YES`, which simulates denial inside Lumera without changing system settings. The status line then reads "Denied (simulated for testing)". |
| The real system prompt | Not triggered during development. It would change this Mac's privacy settings, and it's shown by macOS, not Lumera. |

## Data handling

- No telemetry, crash uploads, analytics or account. The only network use is Sparkle checking
  macloving.app for updates (the app's version and macOS version, as every Sparkle check sends) and
  downloading an update you accept. Images, documents and file names never leave this Mac.
- The Diagnostics pane in Settings shows local information only: versions, GPU, memory, quality
  tier, frame timings and last launch time. **Save Diagnostics Report…** writes a text file only
  where you choose. File paths are redacted unless you turn on "Include file paths", and nothing
  is ever sent.
- Recent documents use the standard macOS recents list; linked assets use security-scoped
  bookmarks stored inside the document.
- Preferences are stored in the app's sandbox container
  (`~/Library/Containers/com.macloving.lumera/`).
