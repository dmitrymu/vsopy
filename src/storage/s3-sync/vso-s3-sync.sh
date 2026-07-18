#!/usr/bin/env bash

set -euo pipefail

# Config variables — overridden by sourcing the config file.
SOURCE_DIR=""
BUCKET=""
PREFIX=""
ENDPOINT_URL=""
PROFILE=""
MAX_SECONDS=3600
DRY_RUN=0
MOUNT_POINT=""
MOUNT_CMD=""
START_EPOCH=0
# Optional: path to a dedicated AWS CLI config and credentials file.
# Set in s3-sync.conf to keep AWS settings separate from ~/.aws/config.
AWS_CONFIG_FILE=""
AWS_SHARED_CREDENTIALS_FILE=""

CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/vso-s3-sync/vso-s3-sync.conf"
CLI_DRY_RUN=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --config)
            [[ -n "${2:-}" ]] || { echo "--config requires a file path" >&2; exit 2; }
            CONFIG_FILE="$2"
            shift 2
            ;;
        --dry-run)
            CLI_DRY_RUN=1
            shift
            ;;
        --help)
            cat <<'EOF'
Usage: vso-s3-sync.sh [--config FILE] [--dry-run]

Reads all configuration from FILE (default: ~/.config/vso-s3-sync/vso-s3-sync.conf).
--dry-run is command-line only and overrides config.
EOF
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

# shellcheck source=/dev/null
[[ -f "$CONFIG_FILE" ]] && source "$CONFIG_FILE"

# DRY_RUN is intentionally command-line only.
DRY_RUN="$CLI_DRY_RUN"

# Export AWS env vars if set in config so aws CLI picks them up.
[[ -n "$AWS_CONFIG_FILE" ]]             && export AWS_CONFIG_FILE
[[ -n "$AWS_SHARED_CREDENTIALS_FILE" ]] && export AWS_SHARED_CREDENTIALS_FILE

log() {
    echo "[$(date -Iseconds)] $*"
}

die() {
    echo "$*" >&2
    exit 2
}

validate() {
    [[ -f "$CONFIG_FILE" ]] || die "Config file not found: $CONFIG_FILE"
    [[ -n "$SOURCE_DIR" && -n "$BUCKET" ]] || die "SOURCE_DIR and BUCKET must be set in $CONFIG_FILE"
    [[ "$EUID" -ne 0 ]] || die "Refusing to run as root. Use a regular user account."
    [[ "$MAX_SECONDS" =~ ^[0-9]+$ ]] && [[ "$MAX_SECONDS" -gt 0 ]] || die "--max-seconds must be a positive integer."

    if [[ -n "$MOUNT_POINT" ]] && ! mountpoint -q "$MOUNT_POINT"; then
        [[ -n "$MOUNT_CMD" ]] || die "$MOUNT_POINT is not mounted and MOUNT_CMD is not set."
        log "Mounting $MOUNT_POINT ..."
        eval "$MOUNT_CMD" || die "Failed to mount $MOUNT_POINT"
    fi

    [[ -d "$SOURCE_DIR" ]] || die "Source directory does not exist: $SOURCE_DIR"

    command -v aws >/dev/null 2>&1 || die "aws CLI is required but not found in PATH."
    command -v gzip >/dev/null 2>&1 || die "gzip is required but not found in PATH."
    command -v timeout >/dev/null 2>&1 || die "timeout command is required but not found in PATH."
}

build_s3_destination() {
    local bucket="$1"
    local prefix="$2"
    if [[ -z "$prefix" ]]; then
        echo "s3://${bucket}"
    else
        prefix="${prefix#/}"
        echo "s3://${bucket}/${prefix}"
    fi
}

time_left() {
    local now left
    now=$(date +%s)
    left=$((START_EPOCH + MAX_SECONDS - now))
    if [[ "$left" -lt 0 ]]; then
        echo 0
    else
        echo "$left"
    fi
}

require_time_left() {
    local left
    left=$(time_left)
    if [[ "$left" -le 0 ]]; then
        log "Time limit reached. Stopping."
        exit 124
    fi
}

compress_fits() {
    local compressed_count=0
    local would_compress_count=0
    log "Phase 1/2: compress FITS files in place"

    while IFS= read -r -d '' file; do
        require_time_left
        if [[ "$DRY_RUN" -eq 1 ]]; then
            log "DRY-RUN: would compress: $file"
            would_compress_count=$((would_compress_count + 1))
        else
            log "Compressing: $file"
            gzip -n -9 -f "$file"
            compressed_count=$((compressed_count + 1))
        fi
    done < <(find "$SOURCE_DIR" -type f -name '*.fits' -print0)

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY-RUN: compression skipped. Files that would be compressed: $would_compress_count"
    else
        log "Compression completed. Files compressed: $compressed_count"
    fi
}

upload_to_s3() {
    local s3_dest upload_time_left
    local -a aws_args

    s3_dest=$(build_s3_destination "$BUCKET" "$PREFIX")
    log "Phase 2/2: upload to S3"
    log "Destination: $s3_dest"

    aws_args=(s3 sync "$SOURCE_DIR" "$s3_dest" --exclude "*.fits" --no-progress)
    if [[ -n "$ENDPOINT_URL" ]]; then
        aws_args+=(--endpoint-url "$ENDPOINT_URL")
    fi
    if [[ -n "$PROFILE" ]]; then
        aws_args+=(--profile "$PROFILE")
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
        aws_args+=(--dryrun)
    fi

    upload_time_left=$(time_left)
    if [[ "$upload_time_left" -le 0 ]]; then
        log "Time limit reached before upload."
        exit 124
    fi

    log "Upload started. Time left: ${upload_time_left}s"
    timeout --signal=TERM "$upload_time_left" aws "${aws_args[@]}"
    log "Upload completed successfully"
}

main() {
    validate

    START_EPOCH=$(date +%s)
    log "Start"
    log "Config: $CONFIG_FILE"
    log "Source: $SOURCE_DIR"
    log "Max seconds: $MAX_SECONDS"

    compress_fits
    upload_to_s3

    log "Completed. Elapsed seconds: $(( $(date +%s) - START_EPOCH ))"
}

main