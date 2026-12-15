import AppKit
import ScribeKit

// UserNotifications raises an Objective-C exception without a bundle, so say how to run the app instead.
guard Bundle.main.bundleIdentifier != nil else {
    eprintln("ScribeApp only runs from its app bundle. Build it with scripts/build-app.sh and open Scribe.app.")
    exit(1)
}

let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
app.run()
