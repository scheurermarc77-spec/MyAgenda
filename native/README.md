# MyAgenda Native

SwiftUI / EventKit, minimum iOS 17. Existing Scriptable version remains separate.
Generate the Xcode project with xcodegen generate in native/. GitHub Actions checks an unsigned device build. This is not an installable signed release.

Before TestFlight: confirm bundle identifier availability, enroll in Apple Developer Program, create App Store Connect app, configure signing and secure CI credentials, archive/export and upload, then invite testers. Never commit signing keys or Apple credentials.

Prototype: two-column agenda and weekly view, local calendar permissions, search, calendar placement, event creation/editing, locations, past/live styling. Reminder scheduling, final icon, navigation parity and device testing remain outstanding.
