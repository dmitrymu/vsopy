# VSO S3 Sync

This tool compresses FITS files from the NAS archive and uploads them to S3.

## Requirements

1. Compress FITS files with `gzip` and replace originals on NAS:
	`*.fits` becomes `*.fits.gz` and original `*.fits` is removed after successful compression.
1. The script is non-interactive and must be runnable by a scheduler
	(for example `cron`, `systemd` timer, or another job engine).
1. The script must run with a configured time limit and stop when the limit is reached.
1. The script must run as a regular user and must not require `root` privileges.
1. The script must emit execution logs to stdout/stderr, including:
	start/finish timestamps, compression actions (`*.fits` to `*.fits.gz`),
	upload actions/results, and errors. Persistence is handled by cron/systemd log capture.

## Files

- `vso-s3-sync.sh` — main script
- `vso-s3-sync.conf` — configuration template
- `vso-s3-sync.service` — systemd service unit
- `vso-s3-sync.timer` — systemd timer unit
- `install.sh` — installs the above into the user's home directory

## Installation

### 1. Run install once to place the config template

```bash
chmod +x install.sh
./install.sh
```

This copies the config template to `~/.config/vso-s3-sync/vso-s3-sync.conf` and exits.

### 2. Edit the config

```bash
nano ~/.config/vso-s3-sync/vso-s3-sync.conf
```

Set at minimum `SOURCE_DIR` and `BUCKET`. Optionally configure `PREFIX`, `MAX_SECONDS`, and AWS credentials path.

### 3. Create AWS credentials file (optional)

To use a dedicated credentials file instead of `~/.aws/credentials`:

```bash
cat > ~/.config/vso-s3-sync/aws.credentials <<'EOF'
[default]
aws_access_key_id = YOUR_KEY
aws_secret_access_key = YOUR_SECRET
EOF
chmod 600 ~/.config/vso-s3-sync/aws.credentials
```

Then uncomment `AWS_SHARED_CREDENTIALS_FILE` in the config.

### 4. Run install again to enable the timer

```bash
./install.sh --enable
```

By default, `./install.sh` only copies files and does not register the timer.
Use `--enable` when you are ready to register/start it.

### Dry run (manual test)

```bash
~/.config/vso-s3-sync/vso-s3-sync.sh --dry-run
```

`--dry-run` is command-line only and is not read from `vso-s3-sync.conf`.

### Uninstall

```bash
./install.sh --uninstall
```

## Logs

```bash
journalctl --user -u vso-s3-sync.service
```
