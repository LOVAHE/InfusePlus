# InfuseTrakt private injection

`Tweak.m` injects a narrow `NSURLProtocol` into Infuse and rewrites only
the `https://apiz.trakt.tv` host used by Infuse 8.5.1, plus the older
`https://api.trakt.tv` and `https://auth.trakt.tv` hosts, to the configured
self-hosted endpoint. The private `X-Infuse-Key` value is supplied at build
time through the repository secret `INFUSE_TRAKT_KEY`; it is never committed.

Use the **Create private Infuse Plus + Trakt app** workflow. Supply a direct
download URL and the exact SHA-256 of a decrypted Infuse IPA. The workflow
verifies the version and decryption state, scans both input and output with a
fresh ClamAV database, builds this dylib from source, injects InfusePlus and
the private config bundle, verifies both load commands, and creates a draft
release. The self-hosted service still requires each person to approve a
temporary device code with their own account password, so the embedded client
key alone does not grant access to watch history.

The draft IPA contains the shared key. Do not publish the release or attach
the IPA to a public issue. Static malware scanning reduces risk but cannot
prove an IPA is harmless; install it only on devices and signing services you
trust.
