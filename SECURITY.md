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

Keep it in `Server/.env` and the ignored `RyougiWatch/Config.local.xcconfig`. Never commit either local file.

## Deployment guidance

- Keep the Bridge bound to `127.0.0.1`.
- Expose only the Bridge through an authenticated HTTPS tunnel or reverse proxy.
- Keep the OpenClaw Gateway on loopback.
- Use a separate random token for the Bridge and the Gateway.
- Rotate any token that has appeared in source, screenshots, logs, or a public build.

## Distribution boundary

The current Watch app reads its token from private build settings. That is suitable for a self-hosted personal build. A token embedded in a distributed binary can be recovered. Before publishing one app binary for multiple users, replace build-time credentials with a per-user authorization design.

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
