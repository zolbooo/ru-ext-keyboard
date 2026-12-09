# App Store submission package

The copy in `metadata` is ready to paste into App Store Connect. Replace every
`<...>` placeholder before submitting.

## App record

- Platform: iOS
- Name: `Русская+` (`Russian+` in the en-US localization; the installed app and
  keyboard always appear as `Русская+`)
- Primary language: Russian
- Bundle ID: `com.nomadsim.ru-mn-ext-kbd`
- SKU: choose a stable internal value, for example `ru-ext-keyboard-ios`
- Primary category: Utilities
- Secondary category: Productivity
- Price: Free
- Version: 1.0
- Copyright: `2026 <legal owner name>`
- Age rating: answer the questionnaire accurately; the current app contains no
  objectionable content, accounts, commerce, web access, or user-generated content.

## Privacy and compliance

- App Privacy: select **No, we do not collect data from this app**.
- Tracking: no.
- Privacy Policy URL: publish `PRIVACY.md` at a stable, public HTTPS URL and enter
  that URL in App Store Connect.
- Export compliance: the bundle declares that it does not use non-exempt
  encryption (`ITSAppUsesNonExemptEncryption = NO`).
- Content rights: the app does not contain third-party content.
- Advertising identifier: not used.
- Privacy manifest: the keyboard extension bundles
  `RussianExtendedKeyboard/Keyboard/PrivacyInfo.xcprivacy`, declaring no tracking,
  no collected data, and `NSPrivacyAccessedAPICategorySystemBootTime` with reason
  `35F9.1` (`ProcessInfo.systemUptime` measures in-app touch timing on device).

## Required owner inputs

- Publish `SUPPORT.md` and `PRIVACY.md` at stable public HTTPS URLs, add a
  monitored contact address to the support page, and replace the URL placeholders
  in both localizations.
- Add the legal copyright owner.
- Enter an App Review contact name, email, and international-format phone number.
- Complete Agreements, Tax, and Banking plus trader-status declarations that
  apply to the account and selected storefronts.

## Screenshots

Capture real UI on the newest available 6.9-inch iPhone simulator or device
(accepted portrait sizes include 1260×2736, 1290×2796, and 1320×2868) and on a
13-inch iPad (2064×2752 or 2048×2732 portrait) because the app supports both
families. Upload at least one screenshot per required device class; three are
recommended:

1. The host app's setup instructions.
2. The enabled Русская+ keyboard on the letters page, with no personal text.
3. The long-press popup showing `ө`, `ү`, or `₮`.

Use PNG or JPEG without transparency. Do not mock or composite keyboard UI that
does not appear in the submitted build.

## Final submission sequence

1. Test install, enable, typing, globe-key switching (system key on Face ID
   iPhones, in-keyboard key on iPad and Touch ID iPhones), long-press variants,
   rotation, dark mode, iPad layout, and operation with Full Access off on physical devices.
2. Archive the shared `RussianExtendedKeyboard` scheme in Release configuration.
3. Validate the archive, resolve every warning, and upload it to App Store Connect.
4. Select the processed build for version 1.0, add screenshots and the metadata.
5. Complete privacy, age-rating, pricing, availability, compliance, and review
   contact sections; paste `review-notes.txt`; then submit for review.
