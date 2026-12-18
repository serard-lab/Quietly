---
kind: facet
scopes: **
facets: security
---
# Security: secrets, pins and publication rights

## Secrets

| Secret | Lives only in | Used for |
| --- | --- | --- |
| `PSGALLERY_API_KEY` | the `psgallery` environment secret | Gallery publication |
| `GITHUB_TOKEN` (ephemeral, `packages: write`) | the workflow run | GHCR publication |
| the workspace `.env` | the developer's checkout | local configuration |

- Never commit the workspace `.env`, print its token, pass it as a native command argument or copy it into a report.
- Never stage or publish a private `.env` wholesale. Never evaluate dotenv contents; never print unrelated values: see [environment](environment.md).
- Never use PSGallery credentials for GHCR.
- Never add `PSGALLERY_API_KEY` as a repository or organization secret: `release-tags.yml` passes that name to `publish-psgallery.yml`, whose every job could then read the value. Passing rule: [workflows](workflows.md).
- GHCR login reads the token from stdin and uses a private temporary auth file deleted on exit.
- Artifact preparation has no Gallery secret. Publication downloads and verifies the exact prepared files.
- Publication fixtures use aliases and a non-secret placeholder. Never substitute a real Gallery key, and never send a real publication as a test.

```powershell
# wrong: the token is visible in the process list and in logs
docker login ghcr.io -u $actor -p $token
# right: stdin
$token | docker login ghcr.io -u $actor --password-stdin
```

## Privacy

- Treat a user name, an email address and a home path as private. Never hard-code them in a script, a doc or a report: resolve paths at run time.
- Never include secrets, generated artifacts or another task's unfinished work in a commit.

## Supply chain

| Input | Pin |
| --- | --- |
| PowerShell host archives | exact hashes in `build/powershell-hosts.lock.json` |
| .NET SDK archives | canonical SHA-512 from official metadata |
| CI base images | tag index digests, verified bytes and platforms |
| CI images | pulled by digest, checked against source, fingerprint and architecture labels |
| profilers and test tools | checksum-pinned, private cache |
| GitHub actions | commit SHA |

- Network, TLS and authentication failures stay Unknown. Never infer absence from them, and never silently select another tag or version.
- A fork without private cache access falls back to a local build, never to an unverified image.
- CI images contain only the test toolchain: no workspace sources, `.env`, tokens or native business output.
- Keep reviewed versions, origins and hashes of external inputs in their dedicated locks: see [dependencies](dependencies.md).

## Who may publish

| Action | Allowed from |
| --- | --- |
| push an image to GHCR | the upstream develop workflow only |
| publish a module to the Gallery | a matching module tag pushed to the original repository |
| anything from a pull request, a branch, a fork or a manual dispatch | never publishes |

- The `psgallery` environment allows the `FrenchExDev2.QuietCli.Core.PoSh/v*` and `FrenchExDev2.QuietCli.Git.PoSh/v*` tag namespaces. A configured approval protection still applies and is never disabled implicitly.
- Never bypass a check, use a CI-skip commit directive, or merge with `--admin`.
- Remote `develop` protection requires pull requests and the successful `QuietCli required CI` check, including for administrators.

## Input handling

- Read manifests, profiles, policies and dotenv files as inert data. Never execute them.
- Reject DTDs, links and paths outside the selected checkout before writing a batch.
- Reject filesystem links in inspected script trees.
- Fuzz every parser of external input; only typed errors may occur: see [testing](testing.md).

## Destructive actions

- No force push, tag replacement or retry that overwrites a published identity.
- Never delete a branch, an archive or a diagnostic implicitly. `Merge-PullRequest.ps1` deletes the source branch by default; pass `-NoBranchDelete` to keep it.
