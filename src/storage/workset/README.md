# Workset

Workset mirrors selected session subtrees from an S3 archive into a local image root. It maintains a local image cache for the existing package so the package can read images from a local directory without changing its normal interface.

## Overview

Workset manages the image input side only. It copies session data from S3 into a local image directory using the same `tag/object` convention expected by the package. The S3 archive root is configured once and reused for subsequent commands, and the tool resolves each remote session path as `<s3-prefix>/<tag>/<object>`.

## Installation

For now the tool is used directly from the repository checkout:

```bash
src/storage/workset/vso-workset --help
```

## Commands

The commands below show the intended operation names and arguments in a compact form. The archive prefix is stored in the state file after the first successful configuration step and is reused for subsequent commands.

### sync

Mirror one session subtree from the S3 archive into the local image root.

```bash
src/storage/workset/vso-workset sync --tag 20250122 --object SA26 --image-dir /srv/public/img
```

### prune

Remove a locally mirrored session subtree.

```bash
src/storage/workset/vso-workset prune --tag 20250122 --object SA26 --image-dir /srv/public/img
```

### list

List sessions that are present locally and tracked by the state file.

```bash
src/storage/workset/vso-workset list --image-dir /srv/public/img
```

## Path convention

The tool uses the same session path convention as the package:

- remote session path: `<s3-prefix>/<tag>/<object>`
- local session path: `<image-dir>/<tag>/<object>`

Example:

- Remote: `s3://<bucket>/<prefix>/20250122/SA26`
- Local: `/srv/public/img/20250122/SA26`

## State file

Workset stores its state in:

```text
<image-dir>/.vso-workset-state.json
```

The state file records the configured S3 archive root, the local image root, and the list of mirrored sessions. Each session entry stores only canonical identifiers and minimal sync metadata. Remote and local session paths are derived at runtime from `s3_prefix`, `image_dir`, `tag`, and `object`.

Sync commit rule:

- run session sync first
- if sync exits with code 0, write or update session entry (`tag`, `object`, `last_synced`)
- if sync fails or is aborted, do not write session state for that run

Example schema:

```json
{
  "version": 1,
  "s3_prefix": "s3://example-bucket/archive",
  "image_dir": "/srv/public/img",
  "sessions": [
    {
      "tag": "20250122",
      "object": "SA26",
      "last_synced": "2026-08-08T00:00:00Z"
    }
  ]
}
```

Derived paths:

- remote session path: `<s3-prefix>/<tag>/<object>`
- local session path: `<image-dir>/<tag>/<object>`

## Options

Common options:

- `--tag` / `-t`: session tag
- `--object` / `-O`: object name
- `--image-dir`: local image root used for mirroring
- `--s3-prefix`: S3 prefix for the archive root
- `--dry-run`: preview actions without changing data
- `--runtime-limit`: stop long-running operations after a fixed runtime budget

## Behavior

- Operations are session-subtree based rather than file-by-file.
- Sync is idempotent and can be rerun safely for recovery after abort.
- Local data is treated as a cache, not as the authoritative source.
- Repeated runs are safe and idempotent.
- Large transfers can be interrupted and resumed by the state file.
- Session state is committed only after successful sync completion.
