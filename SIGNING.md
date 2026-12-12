# Signing requirements

CardFace must be installed as a standalone app signed with **Apple Development**.

- Use your own Apple ID with a development provisioning profile.
- The profile's App ID must match the app's bundle ID, or use a wildcard App ID.
- `get-task-allow` must be true.
- Do **not** use Ad Hoc / Distribution / enterprise profiles for this exploit; they are rejected by the VoiceShortcuts service.
- Do **not** run it inside LiveContainer.
- Free Apple IDs are limited to 3 apps per device and 7-day profiles.
- Do not commit or publish signed IPAs, provisioning profiles, or device UDIDs.
