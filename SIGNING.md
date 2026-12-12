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

## Default bundle ID

The project default is `com.example.cardface` and is unchanged. Do not edit the project's `PRODUCT_BUNDLE_IDENTIFIER` just to match a profile. If your signing profile's App ID differs, change a **copy of the IPA** (or pass a temporary bundle ID at signing time), not the project default.

## If your signing profile uses a different App ID

Many signing tools use an existing profile/App ID (for example `TEAM.some.app`) that does not match the IPA's default `com.example.cardface`. The IPA's `CFBundleIdentifier` must be changed to the profile's bundle ID before signing.

```bash
./scripts/set-bundle-id.sh CardFace-1.4-build7-unsigned.ipa com.yourteam.cardface
```

Then sign the resulting IPA with the matching profile. A wildcard App ID also works; the generated `application-identifier` must match the final bundle ID.
