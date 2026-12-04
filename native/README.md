# MyAgenda Native

SwiftUI / EventKit. Minimum iOS 17. The existing Scriptable version remains separate.

## Build verification
GitHub Actions: MyAgenda iOS compile check. Generates the existing icon from the repository's 180px RGB PNG (upscaled to 1024px), generates the Xcode project with XcodeGen and builds without signing. The generated icon is a provisional asset.

## TestFlight setup
1. Complete Apple Developer Program enrollment and accept required agreements.
2. Register an explicit App ID (proposed bundle ID: ch.myagenda.personal; verify availability before use).
3. Create the matching iOS application record in App Store Connect.
4. Request App Store Connect API access if necessary. Create a team API key with permissions sufficient for Xcode automatic signing/provisioning and uploads. Team keys can access all apps according to their role; keep access limited and revoke unused keys.
5. Create the GitHub Actions environment named testflight with deployment restricted to main; add environment secrets ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY (entire .p8 file text), APPLE_TEAM_ID. Never commit credentials, paste them into chat, or expose them in logs.
6. Run MyAgenda TestFlight on main manually. It generates the icon and project, archives with automatic signing and exports directly to App Store Connect. If automatic signing fails, investigate provisioning permissions or configure a distribution certificate and matching provisioning profile separately.
7. In App Store Connect, complete export compliance information as applicable and add the processed build to a TestFlight internal testing group. Invite the intended tester and install on the device.
8. Validate calendar permissions, creation/edit/deletion, recurrence, sync, reminders, historical dates, one-year search, two columns, weekly/month views and accessibility on the iPhone.

## Status
Build 4 was reported successful by the user before icon/workflow changes. New unsigned build and signed TestFlight workflow not yet verified. Apple enrollment, credentials, application registration, device testing and optional automatic release trigger remain outstanding. Reminder schedules refresh on app launch/activation and calendar changes observed while running, not guaranteed when closed. No calendar data needs to be uploaded by this workflow.
