# Smart Icons on Ofuq 1.7

Run `bash Tests/SmartIcons/run.sh` from the repository root. The same checks run before the GitHub Actions build. Apple hosts generate PNGs and use the production ImageIO decoder. Linux substitutes an in-memory decoder only for the integration fixtures. HTTP responses are simulated in this suite. The tests never download apps or make an App Store search.

`Feed.swift` and `Measure.swift` are separate command-line entry points for use with a compiled AltSourceKit module. Pass local JSON snapshots to Feed. Compile Measure separately against each revision of AltSourceKit and pass one file per process. Use identical input and compiler options. Measure time includes the first 14 row models. It excludes rendering, downloading and decoding artwork. Measure peak RSS externally. Feed accepts private snapshots locally. Do not commit the feeds.

## Provider configuration

- No API keys or external accounts are required for the default configuration. The built-in artwork catalog in `Ksign/Utilities/SmartIcons/IconMatching.swift` references the project's existing feed. Register approved custom icons with an exact name and bundle. Add a platform and exact edition to each game mapping. When revoking or replacing rights, remove affected entries and increment the cache schema in SmartIconService.
- Keep `IconCatalog.appleEnabled` false and `licensedTracks` empty unless the intended use and attribution are independently authorized. The user switch cannot grant a license. The optional adapter only accepts allowed track IDs, never persists their artwork and includes a store link. No third-party game database is queried.
- Scores are thresholds for approved candidates. Original feed URLs are explicit associations, not results of a fuzzy search. Validate any new mapping against the specific edition, developer and artwork rights. Debug builds show per-session counts and the review queue in Smart Icons settings. A low score never modifies a feed or the local app.
- Disk capacity is the `IconCache` initializer's byte limit. Source icons are fetched on demand. Retry missing clears negative results and renews visible tasks. A full clear affects only the dedicated icon cache. It does not remove downloaded applications, source data or certificates.
- Build on the existing GitHub macOS workflow or with the repository's Xcode and dependency preparation steps. The resulting Ofuq.ipa needs signing for the target device before testing. No version, provisioning or installation changes are required by the artwork feature.
