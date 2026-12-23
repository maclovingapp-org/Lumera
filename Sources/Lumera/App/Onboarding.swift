import MaclovingOnboarding

/// First-run onboarding, built on the shared Macloving template. It shows once, can be skipped,
/// and reopens from Help › Welcome to Lumera. Lumera asks for no permission up front: Photos
/// access is requested only when someone chooses Save to Photos, so there is no permission page.
@MainActor
enum LumeraOnboarding {
    @OnboardingBuilder
    static func pages() -> [OnboardingPage] {
        OnboardingPage.welcome(
            title: "Welcome to Lumera",
            message: "Edit photos, paint, and design posters and mockups in layered documents. Everything runs on this Mac.",
            items: [
                OnboardingItem(symbol: "square.3.layers.3d", title: "Layers you can change later",
                               detail: "Adjustments, effects and masks stay editable."),
                OnboardingItem(symbol: "paintbrush.pointed", title: "Paint, retouch and select",
                               detail: "Brushes, clone and heal, and Select Subject."),
                OnboardingItem(symbol: "textformat", title: "Shapes and type",
                               detail: "Vector shapes, paths and text that stay sharp."),
            ]
        )
        OnboardingPage.features(
            id: "start",
            title: "Ways to start",
            message: "The Welcome window opens at launch with all of these.",
            symbol: OnboardingSymbol("plus.rectangle.on.rectangle"),
            items: [
                OnboardingItem(symbol: "plus.rectangle", title: "New document (⌘N)",
                               detail: "Pick a size or a preset for print, screen or social posts."),
                OnboardingItem(symbol: "photo", title: "Open an image (⌘O)",
                               detail: "PNG, JPEG, HEIC, camera RAW, Photoshop, PDF, SVG and video."),
                OnboardingItem(symbol: "rectangle.grid.2x2", title: "Templates and mockups",
                               detail: "Posters, social posts and product mockups to edit."),
                OnboardingItem(symbol: "doc.on.clipboard", title: "From the clipboard (⌥⌘N)",
                               detail: "Turn a copied image into a new document."),
            ]
        )
        OnboardingPage.done(
            title: "Good to know",
            items: [
                OnboardingItem(symbol: "cpu", title: "Smart tools run on this Mac",
                               detail: "Select Subject, Remove Background and object removal upload nothing."),
                OnboardingItem(symbol: "photo.on.rectangle", title: "Photos access only when you ask",
                               detail: "Save to Photos asks to add images. Lumera can't read your library."),
                OnboardingItem(symbol: "questionmark.circle", title: "Help is in the Help menu",
                               detail: "Lumera Help (⌘?) covers every tool. This tour is there too."),
            ],
            finishTitle: "Start Using Lumera"
        )
    }
}
