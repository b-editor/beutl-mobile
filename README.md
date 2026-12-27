# Beutl mobile

A phone and tablet app that remotely controls the agent in [Beutl](https://github.com/b-editor/beutl), the video
editor, running on your desktop.

**Status:** early development. The app builds and opens a placeholder screen; the features below are planned and
tracked in the [project](https://github.com/orgs/b-editor/projects/14).

- **Projects:** the first screen lists the projects on the paired desktop, the ones whose agent works or waits for
  you first.
- **Agent:** opening a project shows its live picture on a stage above the agent conversation, so you can ask for
  edits from your phone and see them happen.
- **Preview:** tap the stage for the full live preview with the transport and the timeline. On an iPad, the agent and
  the preview sit side by side.

The app will pair with a desktop through your Beutl account: sign in with the same account on both, then approve the
phone in Beutl on the desktop. The desktop side and the protocol are tracked in
[b-editor/beutl#5521](https://github.com/b-editor/beutl/issues/5521); the protocol is specified in
[`docs/remote-control/README.md`](https://github.com/b-editor/beutl/blob/main/docs/remote-control/README.md).

The iOS app comes first. Android follows after the iOS app's first version; see [`android/`](android).

## Repository layout

| Path | Contents |
|---|---|
| `ios/` | The iOS and iPadOS app (SwiftUI, iOS 26 or later) |
| `android/` | Placeholder for the Android app |
| `protocol/` | The protocol schema and the Beutl commit it was taken from |
| `scripts/` | The protocol type generator and the remote control vector generator |
| `docs/` | Design spec for the screens, shared frame transition and platform conventions |

## Building the iOS app

Requirements: Xcode 27.2 or later, with an iOS 26 or later simulator runtime to run the app and tests.

The screen designs and motion conventions are documented in [`docs/design-spec.md`](docs/design-spec.md).

```sh
open ios/BeutlMobile.xcodeproj
```

Or from the command line:

```sh
cd ios
# Build without a simulator runtime installed
xcodebuild build -project BeutlMobile.xcodeproj -scheme BeutlMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
# Run the unit tests
xcodebuild test -project BeutlMobile.xcodeproj -scheme BeutlMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -collect-test-diagnostics never \
  CODE_SIGNING_ALLOWED=NO
```

`-collect-test-diagnostics never` skips the simulator's post-test diagnostics collection, which can make a local
`xcodebuild test` run stay alive long after it printed the test results. CI uses the same flag.

To run it on a device, choose your own team under Signing & Capabilities. The bundle ID is `net.beditor.beutl-mobile`.

## Protocol types

The Swift types in [`ios/BeutlMobile/Protocol/RemoteProtocol.generated.swift`](ios/BeutlMobile/Protocol/RemoteProtocol.generated.swift)
are generated from the JSON Schema that b-editor/beutl publishes at
[`docs/remote-control/protocol.schema.json`](https://github.com/b-editor/beutl/blob/main/docs/remote-control/protocol.schema.json).
Do not edit them by hand.

- [`protocol/BEUTL_COMMIT`](protocol/BEUTL_COMMIT) pins the b-editor/beutl commit the schema comes from.
- [`protocol/protocol.schema.json`](protocol/protocol.schema.json) is a copy of the schema at that commit.
- [`scripts/generate-swift-protocol.py`](scripts/generate-swift-protocol.py) turns the schema into Swift `Codable`
  types (Python 3.9 or later, standard library only).

To regenerate from the pinned commit:

```sh
scripts/update-protocol.sh
```

To move to a newer protocol, pass a b-editor/beutl commit, branch or tag; the script pins its full SHA:

```sh
scripts/update-protocol.sh main
```

Commit the changed `protocol/` files and the generated Swift file together. CI regenerates the types and fails if the
result differs from what is committed.

## Remote control client

[`ios/BeutlMobile/RemoteControl/`](ios/BeutlMobile/RemoteControl) is the Swift counterpart of the desktop's
`Beutl.RemoteControl`: the device key, the handshake and sealed frames, the session and the relay transport. Screens
use `RemoteHostConnection`. Its tests check the crypto against vectors written by the C# implementation; see
[`scripts/remote-control-vectors`](scripts/remote-control-vectors) to regenerate them.

While a project's preview is connected, the session runs on the stream's DataChannel
([`PreviewControlChannel`](ios/BeutlMobile/Preview/PreviewControlChannel.swift)) and goes back to the relay when the
stream ends. Only there does the desktop send files over the relay's 64 MiB, such as a longer exported video.

## CI and TestFlight

- [`.github/workflows/ios.yml`](.github/workflows/ios.yml) checks the generated protocol types and builds and tests the
  app on an iOS Simulator for every pull request and every push to `main`.
- [`.github/workflows/testflight.yml`](.github/workflows/testflight.yml) archives the app and uploads it to App Store
  Connect for TestFlight. Run it by hand from the Actions tab. The build number is the workflow's run number.

The TestFlight workflow reads these repository secrets, which a maintainer sets up:

| Secret | Contents |
|---|---|
| `APPLE_TEAM_ID` | The Apple Developer team ID |
| `IOS_DISTRIBUTION_CERTIFICATE_P12_BASE64` | The Apple Distribution certificate and its private key, exported as `.p12` and base64-encoded |
| `IOS_DISTRIBUTION_CERTIFICATE_PASSWORD` | The password of that `.p12` |
| `IOS_APPSTORE_PROFILE_BASE64` | An App Store provisioning profile for `net.beditor.beutl-mobile`, base64-encoded |
| `APP_STORE_CONNECT_API_KEY_ID` | The key ID of an App Store Connect API key (App Manager role or higher) |
| `APP_STORE_CONNECT_API_ISSUER_ID` | The issuer ID of that key |
| `APP_STORE_CONNECT_API_KEY_P8` | The contents of that key's `.p8` file |

For example, `base64 -i distribution.p12 | pbcopy` copies a file in the form these secrets expect.

## App Review

What Apple's review needs from the app, for the App Store and for Notarization alike:

- **Demo:** "Try the Demo" on the sign-in screen opens every screen without an account or a desktop
  ([`ios/BeutlMobile/Demo/`](ios/BeutlMobile/Demo)). Apple accepts a demo in place of a demo account only with its prior
  approval, so ask for that before the first submission, and point to the button in the review notes.
- **Privacy manifest:** [`PrivacyInfo.xcprivacy`](ios/BeutlMobile/PrivacyInfo.xcprivacy) lists the data the app
  collects and why it calls Apple's required reason APIs. Keep it and the App Privacy answers in App Store Connect the
  same.

## License

[MIT](LICENSE), like Beutl.
