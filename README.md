# Русская+ keyboard

An iOS custom keyboard with the standard Russian letter layout and Mongolian
Cyrillic variants:

- Long-press **о** for **ө**
- Long-press **у** for **ү**
- Long-press **₽** for **₮**
- Hold **Space**, then slide left or right to move the cursor
- Tap the globe key to switch to the next installed keyboard

## Run

1. Open `RussianExtendedKeyboard.xcodeproj` in Xcode.
2. Select the **RussianExtendedKeyboard** scheme and an iPhone simulator or device.
3. Run the app.
4. Open **Settings → General → Keyboard → Keyboards → Add New Keyboard**.
5. Choose **Русская+**, then switch to it using the globe key.

Full Access is optional and is used only to enable keyboard haptic feedback.
The app and keyboard contain no networking code and do not collect or transmit
typed text.

App Store metadata, reviewer notes, privacy copy, and the release checklist are
in [`AppStore/`](AppStore/README.md).

## Distribution

- `main` → **Main — TestFlight**: clean Release archive, **TestFlight
  (Internal Testing Only)**, then distribute to the internal tester group.
- `production` → **Production — App Store**: clean Release archive,
  **App Store Connect** preparation, then release from App Store Connect.

Configure both workflows from Xcode's Report navigator using the shared
`RussianExtendedKeyboard` scheme. Promote releases by merging `main` into
`production`; update `MARKETING_VERSION` before promotion. Xcode Cloud provides
the build number automatically.
