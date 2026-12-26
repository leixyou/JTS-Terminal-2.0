# Packages extension v1

Frozen 2026-10-06. This optional, operator-enabled extension lets a node serve
the Companion installation and update packages that the owner publishes, so a
machine does not need a copy from the controlling Mac. It leaves v1 rendezvous,
security-v2, enrollment, desktop-v1, `/v1/info` and `/v1/capabilities`
unchanged. Clients discover it by requesting the index; `404` means the node has
no published packages.

The relay is an untrusted mirror. It never signs, unpacks, executes or rewrites
a package and holds no signing key. An endpoint accepts a package only after it
verifies the owner's signed index with the release public key built into its own
installed copy, and then the exact SHA-256 of the downloaded bytes. A node that
is compromised can withhold or delay packages; it cannot make an endpoint
install bytes the owner did not sign.

## HTTP endpoints

All three are unauthenticated `GET` requests on the public HTTPS origin. Source
rate limits apply. Responses never include request data.

| Path | Success | Notes |
| --- | --- | --- |
| `/v1/packages/index` | `200 application/json`, the exact stored envelope bytes | `Cache-Control: no-cache` |
| `/v1/packages/files/{sha256}` | `200 application/octet-stream`, the exact package bytes | see below |
| `/packages` | `200 text/html; charset=utf-8` | informational listing only |

`{sha256}` is 64 lowercase hex digits. The relay serves only a file that the
current index lists and whose stored size and SHA-256 match that entry. File
responses carry `Content-Length`, `ETag: "<sha256>"`,
an attachment `Content-Disposition` naming `fileName`, and
`Cache-Control: public, max-age=31536000, immutable`. A single
`Range: bytes=<start>-[<end>]` returns `206` with `Content-Range`; an
unsatisfiable range returns `416`. Multiple ranges are not supported.

Unpublished, disabled, malformed or mismatched content returns `404` with
`{"code":"packages_unavailable"}` or `{"code":"package_not_found"}`. The HTML
page shows component, platform, version, file name, size and SHA-256 with a
download link per package. It is not a trust decision: a browser cannot verify
the signature.

## Signed envelope

The index is UTF-8 JSON with exactly two fields:

```json
{"payload":"<base64>","signature":"<base64>"}
```

Both values are canonical standard Base64 with padding. The envelope is at most
131072 bytes and the decoded payload at most 65536 bytes. The signature is
ECDSA P-256 with SHA-256 in IEEE P1363 fixed-width form (64 bytes) over these
exact bytes:

```
"jts-packages-index-v1" 0x0A <payload bytes>
```

The domain prefix keeps an index signature from being accepted as any other
signed JTS document, such as a Windows Companion release manifest signed by the
same release key.

## Payload

The payload is a UTF-8 JSON object with exactly these fields:

| Field | Rule |
| --- | --- |
| `schema` | `"jts-packages-index-v1"` |
| `sequence` | integer from 1 to 9007199254740991; each publication increases it |
| `issuedAtUtc` | `YYYY-MM-DDTHH:MM:SSZ` |
| `packages` | array of 1 to 32 package objects |

Each package object has exactly these fields:

| Field | Rule |
| --- | --- |
| `component` | `^[a-z][a-z0-9-]{0,63}$`; defined: `windows-companion`, `mac-companion` |
| `platform` | `^[a-z][a-z0-9-]{0,31}$`; defined: `windows-x64`, `macos-universal` |
| `version` | `^(0\|[1-9][0-9]{0,8})(\.(0\|[1-9][0-9]{0,8})){1,3}$` |
| `fileName` | `^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`, without `..` and not ending in `.` |
| `size` | integer from 1 to 4294967295 |
| `sha256` | `^[0-9a-f]{64}$` |

Within one index the pair `component`/`platform`, the `sha256` and the
case-insensitive `fileName` are each unique. Unknown or duplicate fields, other
JSON types, non-integer numbers and malformed UTF-8 are rejected. Endpoints
ignore packages whose component or platform they do not handle.

Versions compare numerically part by part; a missing part counts as zero, so
`2.5` equals `2.5.0`. Pre-release labels are not part of the grammar: publish a
preview as a higher numeric version.

## Endpoint rules

1. Verify the envelope and payload as above with the release public key that is
   compiled or sealed into the installed endpoint. There is no runtime, adjacent
   file or relay-supplied key override.
2. Persist the highest accepted `sequence` and reject an index with a lower one.
   Reject `issuedAtUtc` more than 24 hours ahead of the local clock.
3. Offer a package only when its `version` is higher than the installed version
   of the same component and platform. Never downgrade.
4. Download to a private staging file, require the exact `size` and SHA-256, and
   only then hand it to the platform's existing installer or upgrade path. That
   path keeps its own release-manifest checks and administrator consent.
5. A first install fetched through `/packages` in a browser relies on the person
   comparing the shown SHA-256 with a value from a source they already trust,
   such as the JTS Terminal app after it verified the signed index.

## Operator storage

The node reads `<PackagesDirectory>/index.json` (the envelope) and
`<PackagesDirectory>/files/<sha256>` (raw bytes). Publishers upload every file
first and then replace `index.json` atomically. The relay checks the index
structure and each listed file's size and SHA-256 whenever `index.json`
changes. It does not need the release public key and does not verify the
signature; endpoints do. A file that is missing or does not match is not
served, and the rest of the index stays available.

## Fixtures

`fixtures/packages-index.json` is a valid envelope signed by the test key whose
public PEM is the `publicKeyPem` field of `fixtures/release-public-key.json`.
`fixtures/payload.json` is its decoded payload. The key's private half was
discarded after signing and is not a release key.
