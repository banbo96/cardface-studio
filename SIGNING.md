# Signing requirements

CardFace must be installed as a standalone app signed with **Apple Development**.

- Use your own Apple ID with a development provisioning profile.
- The profile's App ID must match the app's bundle ID, or use a wildcard App ID.
- `get-task-allow` must be true.
- Do **not** use Ad Hoc / Distribution / enterprise profiles for this exploit; they are rejected by the VoiceShortcuts service.
- Do **not** run it inside LiveContainer.
- Free Apple IDs are limited to 3 apps per device and 7-day profiles.
- Do not commit or publish signed IPAs, provisioning profiles, or device UDIDs.

## If your signing profile uses a different App ID

Many signing tools use an existing profile/App ID (for example `TEAM.some.app`) that does not match the IPA's default `com.example.cardface`. The IPA's `CFBundleIdentifier` must be changed to the profile's bundle ID before signing.

```bash
./scripts/set-bundle-id.sh CardFace-1.4-build6-unsigned.ipa com.yourteam.cardface
```

Then sign the resulting IPA with the matching Apple Development profile. A wildcard App ID also works; the generated `application-identifier` must match the final bundle ID.
