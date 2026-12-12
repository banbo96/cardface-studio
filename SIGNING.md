# Signing requirements

CardFace must be installed as a standalone app whose signing identity matches its bundle ID.

## Hard requirement

The provisioning profile's **App ID must match the IPA's bundle ID** (or be a wildcard App ID). The runtime entitlement `application-identifier` is normally `TEAM.bundleID`; if the bundle ID and App ID disagree, `siriactionsd` rejects the bookmark request and scanning fails.

## Recommended: Apple Development

- Use your own Apple ID with an Apple Development profile.
- `get-task-allow=true` is the most reliable setup.
- The profile's App ID must match the app's bundle ID, or use a wildcard App ID.
- Do **not** run it inside LiveContainer.
- Free Apple IDs are limited to 3 apps per device and 7-day profiles.
- Do not commit or publish signed IPAs, provisioning profiles, or device UDIDs.

## Ad Hoc / Distribution profiles

Ad Hoc is **not categorically rejected**. Tested on an iPhone 18 Pro running iOS 27.2.1: after changing the IPA's bundle ID to match the Ad Hoc profile's App ID, the app scanned 9 cards in 0.1s even though `get-task-allow=false`.

- If the App ID matches, try the Ad Hoc build first.
- If the scan fails with a connection/permission error, switch to Apple Development.
- Distribution/enterprise profiles are untested; the same App ID rule applies.

## If you only have a purchased/fixed Ad Hoc certificate

A `.p12` certificate does **not** contain an App ID. The `.mobileprovision` profile does, and Apple signs that profile; you cannot edit it. Without access to the seller's Apple Developer account, you cannot generate a new profile for a different bundle ID.

If the seller's profile uses an **explicit App ID** (for example `TEAM.com.vendor.app`) and you have no portal access:

- You **cannot** keep the app's original bundle ID and use that profile. The runtime `application-identifier` will disagree with the app identity, and `siriactionsd` will reject the scan.
- Your realistic options are:
  1. **Ask the seller to reissue the profile** as a wildcard (`TEAM.*`) or with an App ID that matches your bundle ID. The same Distribution certificate can be reused; your device UDID must be included.
  2. **Use your own Apple ID with Apple Development signing** (Xcode, SideStore, AltStore, or Sideloadly). The bundle ID stays unchanged. Free accounts: 7 days / 3 apps. Paid Apple Developer Program: 1 year / 100 devices, and you get your own portal where you can create a wildcard Ad Hoc profile.
  3. **Change a temporary IPA copy's bundle ID** to the profile's App ID (the workaround this project documents).
  4. **Use another signing service** that supports wildcard or custom bundle IDs. Evaluate certificate-revocation, privacy, and service-continuity risks first.
- Do **not** fake the `application-identifier` entitlement: the profile does not authorize it, and runtime checks will still fail.
- Ad Hoc is a distribution method, not a requirement of the exploit. Matching Apple Development signing works too.

CardFace does not use Push Notifications, Associated Domains, or other capabilities that would prevent a wildcard profile from being used.

## Default bundle ID

The project default is `com.cardface.studio`. Do not edit the project's `PRODUCT_BUNDLE_IDENTIFIER` just to match a profile. If your signing profile's App ID differs, change a **copy of the IPA** (or pass a temporary bundle ID at signing time), not the project default.

## If your signing profile uses a different App ID

Many signing tools use an existing profile/App ID (for example `TEAM.some.app`) that does not match the IPA's default `com.cardface.studio`. The IPA's `CFBundleIdentifier` must be changed to the profile's bundle ID before signing.

```bash
./scripts/set-bundle-id.sh CardFace-1.4-build8-unsigned.ipa com.yourteam.cardface
```

Then sign the resulting IPA with the matching profile. A wildcard App ID also works; the generated `application-identifier` must match the final bundle ID.
