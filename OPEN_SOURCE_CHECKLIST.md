# Open Source Release Checklist

Date: 2026-09-09

## Product

- [x] Default display name is Watch AI.
- [x] Default assistant name is AI Assistant.
- [x] Neutral default colors and icon are used.
- [x] ThemeConfig and ThemeManager are present.
- [x] Names, accent, background, bubbles, and avatar are customizable.
- [x] RyougiTheme is optional and documented as an example.
- [x] Core Watch → Bridge → backend architecture is unchanged.
- [x] Bridge mock/CLI/HTTP behavior is unchanged.

## Configuration and security

- [x] A user configures only Bridge URL and token in the app.
- [x] Token is stored in Keychain.
- [x] Token is absent from source, plist, xcconfig, JSON template, and Git.
- [x] No private Bridge, Gateway, FRP, domain, IP, username, path, or personal data is published.
- [x] No Apple Team ID, signing identity, UDID, certificate, or provisioning profile is published.
- [x] `.gitignore` excludes local config, signing, build, log, cache, database, and backup artifacts.
- [x] Full release scan returns 0 confirmed findings.

## Documentation and licensing

- [x] MIT License is included.
- [x] README explains features, architecture, customization, installation, security, testing, and licensing.
- [x] Config.example.json contains theme-only fictional defaults.
- [x] Bridge/backend responsibility is documented.
- [x] Gateway direct public exposure is not required.
- [x] Asset and copyright status is documented.

## Tests

- [x] Clean export contains no private local configuration.
- [x] Clean export security scan passes.
- [x] Release structure tests pass (10/10).
- [x] Bridge isolated tests pass (16/16).
- [ ] Xcode Watch targets compile without private signing.
- [ ] Watch simulator/device installation and theme runtime are verified.

## Git and publication

- [x] New repository contains no old commits or objects.
- [x] No remote, tag, or stash is configured.
- [x] Publication manifest matches the intended public file set.
- [x] No push was performed.
- [ ] Create the first commit with the owner's chosen public Git identity.
- [ ] Run the two unchecked Apple build gates on a compatible Mac.
- [ ] Perform the final human review, then publish manually.
