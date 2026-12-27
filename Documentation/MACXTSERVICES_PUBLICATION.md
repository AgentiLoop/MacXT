# MacXTServices publication and integration

Published public repository: `https://github.com/AgentiLoop/MacXTServices.git`.
Its initial `main` branch has one commit:
`6405dbf455c804f48f4340b57441d7aab8512552`.
The standalone candidate previously had no Git repository, so this is a new
single-commit history rather than a force-push over an existing branch.
No version tag or stable release was created.

MacXTCore and MacXTPlus now reference that remote revision. The root
`Package.resolved` pins the same commit. The resolved root dependency graph
contains four references to Services, all pointing to the remote checkout in
`.build/checkouts/MacXTServices`, with no dependencies of its own.
The embedded source was not deleted; it is no longer used by this root graph.
Auxiliary `.agent` tool manifests were not changed.

## Verification against the published revision

- Remote `main` hash matched the local single-commit package.
- All 40 module files in the fetched checkout matched `EXPORT.json` hashes.
- Root dependency resolution and Debug product build succeeded.
- Root integration: exit 0; 500 reported tests across 14 suites, 47.908 seconds.
- Fetched-package Debug: exit 0; 40 reported tests, 3.982 seconds.
- Fetched-package Release: exit 0; 40 reported tests, 1.050 seconds.
- Five opt-in benchmarks were skipped in each package run. Existing configured
  root skips are not live-guest validation. Test runs were serial.

Logs: `/tmp/services-publish-resolve.log`, `/tmp/services-publish-build.log`,
`/tmp/services-publish-integration.log`, `/tmp/services-publish-debug.log`, and
`/tmp/services-publish-release.log`.

Licenses, provenance, comparison findings, and release qualifications remain in
the published package. Publication does not certify Previous-free origin or
resolve the documented protocol/interoperability follow-ups.