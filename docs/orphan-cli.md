# Review orphaned files with pear

Modified by [oldwinter](https://github.com/oldwinter/Pearcleaner) to document JSON previews.

The maintenance fork adds a read-only preview and checks that linked folders were scanned. Start with either command.

```sh
pear list-orphaned
pear remove-orphaned --dry-run
```

The list prints paths and a count. The preview shows the same candidates with estimated logical sizes in bytes and totals. It skips permission changes, the privileged helper and Trash. Sizes can be incomplete for unreadable contents. For example, a preview with one leftover could look like this.

```text
Dry run: would move these items to Trash:
512 bytes	/Library/Preferences/org.example.OldTool.plist
Total: 1 items, approximately 512 bytes. Nothing removed.
```

Review every path. Matches are heuristic, especially for shared data or apps installed outside the scanned folders. Add other application folders and orphan exclusions in Pearcleaner settings, then preview again. The `pear` symlink and direct executable read the same GUI preferences for the current user.

**Running the bare command `pear remove-orphaned` rescans and moves all current candidates to Trash without prompting.** Files and settings can change between runs. A preview does not reserve or approve a list.

## Read-only JSON for scripts

Use either command to get the same report for an unchanged scan. Listing with `--json` also measures candidate sizes. Removal with `--json` requires `--dry-run` and fails before scanning if you omit it.

```sh
pear list-orphaned --json
pear remove-orphaned --dry-run --json
```

Check the exit status before parsing stdout as one UTF-8 JSON document. Errors go to stderr and return a nonzero status. No report file is created. **Keep output and diagnostics private.** Absolute paths can reveal usernames, application names and personal filenames.

```json
{"candidateCount":1,"candidates":[{"bytes":512,"path":"/Library/Preferences/org.example.OldTool.plist"}],"estimatedBytes":512,"schemaVersion":1}
```

In schema version 1, `candidateCount` counts the entries in `candidates`, sorted by path. Each `bytes` value estimates logical size using the text preview's rules. Unavailable sizes contribute zero, so zero can mean empty or unknown. Directory sizes can be partial. `estimatedBytes` sums the estimates. An empty scan returns the same fields with `candidates` set to `[]` and both totals zero.

## Scan coverage

The CLI reads application bundles directly in `/Applications`, `~/Applications` (if present) and configured folders. These roots can be symbolic links. If a link inside a root points to a directory the scan never reached, add the target to the application folders. This includes directories inside an app bundle, where traversal normally stops.

A missing required folder, broken application link, unreadable or unidentified app, empty inventory or unreadable search directory stops both commands with a nonzero status before cleanup. Check the reported path and retry the preview. Use `pear remove-orphaned --help` for usage without scanning.

## Regression check

On macOS with Swift and a local checkout of the pinned swift-argument-parser 1.6.1 dependency, run the following from the repository root.

```sh
bash Tests/OrphanCLI/run.sh /path/to/swift-argument-parser
```

The runner compiles the CLI and reverse search with synthetic app bundles and mocked preferences, search locations, helper and Trash. It runs the temporary executable directly and through a symlink, without launching the installed app.
