# Security Policy

## Reporting

Do not publish credentials, private service addresses, chat transcripts, device identifiers, or exploitable deployment details in a public issue. Report a security problem privately to the repository owner through GitHub's security reporting feature.

## Credential policy

This repository must never contain:

- Bridge, Gateway, API, or tunnel tokens.
- Private keys, certificates, provisioning profiles, or signing secrets.
- Live Bridge, Gateway, proxy, or LAN addresses.
- Apple Team IDs, personal Bundle identifiers, device UDIDs, or user paths.
- Databases, logs, chat exports, or diagnostic captures from a real deployment.

Generate a fresh Bridge token for each deployment:

```sh
python3 -c 'import secrets; print(secrets.token_urlsafe(32))'
```

Keep it in `Server/.env`. In the Watch app, enter the same token through `History → Settings → Bridge Pairing`; it is saved in the Keychain. An ignored `RyougiWatch/Config.local.xcconfig` is available only for optional private build-time defaults. Never commit any of these local files.

## Deployment guidance

- Keep the Bridge bound to `127.0.0.1`.
- Expose only the Bridge through an authenticated HTTPS tunnel or reverse proxy.
- Keep the OpenClaw Gateway on loopback.
- Use a separate random token for the Bridge and the Gateway.
- Rotate any token that has appeared in source, screenshots, logs, or a public build.

## Distribution boundary

The public Watch app accepts a per-user Bridge URL and token at runtime, so one source release can be built without shared credentials. A token embedded through optional build settings can be recovered from a distributed binary. Do not distribute a signed build that contains another person's credentials.

## Release audit

Run:

```sh
python3 scripts/audit_release.py
```

For an exact-value check, keep a list of known private values outside the repository and pass its path:

```sh
python3 scripts/audit_release.py --known-values-file /path/outside/repository/private-values.txt
```

The scanner reports categories, paths, and line numbers without printing matched values.
