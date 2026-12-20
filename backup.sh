
#!/usr/bin/env bash

# ============================================================
# AUTOMATED BACKUP AND RECOVERY SYSTEM
# Linux System Administration Toolkit
# CSE 210 - Operating Systems Lab
#
# Single-file advanced backup management application
# Version: 2.0
# ============================================================

set -o pipefail
umask 077

# ============================================================
# 01. GLOBAL CONFIGURATION
# ============================================================

APP_NAME="Automated Backup and Recovery System"
APP_VERSION="2.0"
APP_AUTHOR="CSE 210 Project Group"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="$SCRIPT_DIR/backup.conf"
BACKUP_DIR="$SCRIPT_DIR/backups"
LOG_DIR="$SCRIPT_DIR/logs"
LOG_FILE="$LOG_DIR/backup.log"
ERROR_LOG="$LOG_DIR/error.log"
REPORT_DIR="$SCRIPT_DIR/reports"
TEMP_DIR="$SCRIPT_DIR/tmp"
MANIFEST_DIR="$SCRIPT_DIR/manifests"

RETENTION_DAYS=30
MAX_BACKUP_SIZE=0
MIN_FREE_SPACE_MB=100
COMPRESSION_LEVEL=6
CHECKSUM_ALGORITHM="sha256"
ENCRYPTION_ENABLED=false
NOTIFICATION_ENABLED=false
EMAIL_ADDRESS=""
AUTO_VERIFY=true
AUTO_CLEANUP=false
QUIET_MODE=false
DEBUG_MODE=false
COLOR_ENABLED=true

CURRENT_USER="${USER:-unknown}"
HOSTNAME_VALUE="$(hostname 2>/dev/null || echo unknown)"
START_TIME="$(date +%s)"

# ============================================================
# 02. COLOR DEFINITIONS
# ============================================================

if [[ -t 1 && "$COLOR_ENABLED" == true ]]; then
    RED=$'\033[0;31m'
    GREEN=$'\033[0;32m'
    YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'
    MAGENTA=$'\033[0;35m'
    CYAN=$'\033[0;36m'
    WHITE=$'\033[1;37m'
    BOLD=$'\033[1m'
    DIM=$'\033[2m'
    RESET=$'\033[0m'
else
    RED=""
    GREEN=""
    YELLOW=""
    BLUE=""
    MAGENTA=""
    CYAN=""
    WHITE=""
    BOLD=""
    DIM=""
    RESET=""
fi

# ============================================================
# 03. TERMINAL OUTPUT FUNCTIONS
# ============================================================

print_line() {
    printf '%*s\n' "${1:-65}" '' | tr ' ' '='
}

print_header() {
    clear 2>/dev/null || true
    echo -e "${CYAN}"
    print_line 68
    printf "%34s\n" "$APP_NAME"
    printf "%35s\n" "Version $APP_VERSION"
    print_line 68
    echo -e "${RESET}"
}

info() {
    echo -e "${CYAN}[INFO]${RESET} $*"
}

success() {
    echo -e "${GREEN}[SUCCESS]${RESET} $*"
}

warning() {
    echo -e "${YELLOW}[WARNING]${RESET} $*"
}

error() {
    echo -e "${RED}[ERROR]${RESET} $*" >&2
}

debug() {
    [[ "$DEBUG_MODE" == true ]] && \
        echo -e "${DIM}[DEBUG] $*${RESET}"
    return 0
}

fatal() {
    error "$*"
    exit 1
}

pause_screen() {
    echo
    read -rp "Press Enter to continue..."
}

ask_yes_no() {
    local question="$1"
    local answer

    while true; do
        read -rp "$question [y/n]: " answer

        case "${answer,,}" in
            y|yes) return 0 ;;
            n|no) return 1 ;;
            *) warning "Please enter y or n." ;;
        esac
    done
}

print_progress() {
    local current="$1"
    local total="$2"
    local width=40
    local percent=0

    if (( total > 0 )); then
        percent=$((current * 100 / total))
    fi

    local filled=$((percent * width / 100))
    local empty=$((width - filled))

    printf "\r["
    printf "%${filled}s" '' | tr ' ' '#'
    printf "%${empty}s" '' | tr ' ' '-'
    printf "] %3d%%" "$percent"
}

# ============================================================
# 04. DIRECTORY INITIALIZATION
# ============================================================

initialize_directories() {
    local directory

    for directory in \
        "$BACKUP_DIR" \
        "$LOG_DIR" \
        "$REPORT_DIR" \
        "$TEMP_DIR" \
        "$MANIFEST_DIR"
    do
        if ! mkdir -p "$directory"; then
            fatal "Cannot create directory: $directory"
        fi
    done

    touch "$LOG_FILE" "$ERROR_LOG" || \
        fatal "Cannot initialize log files."

    chmod 700 "$BACKUP_DIR" "$LOG_DIR" \
        "$REPORT_DIR" "$TEMP_DIR" "$MANIFEST_DIR"
}

# ============================================================
# 05. LOGGING SYSTEM
# ============================================================

write_log() {
    local level="$1"
    shift

    local message="$*"
    local timestamp

    timestamp="$(date '+%Y-%m-%d %H:%M:%S')"

    printf '[%s] [%s] [%s] %s\n' \
        "$timestamp" "$level" "$CURRENT_USER" "$message" \
        >> "$LOG_FILE"
}

log_info() {
    write_log INFO "$*"
}

log_warning() {
    write_log WARNING "$*"
}

log_error() {
    write_log ERROR "$*"
    printf '[%s] %s\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" "$*" \
        >> "$ERROR_LOG"
}

log_debug() {
    [[ "$DEBUG_MODE" == true ]] && write_log DEBUG "$*"
    return 0
}

log_operation() {
    local operation="$1"
    local source="$2"
    local destination="$3"
    local status="$4"

    write_log OPERATION \
        "Operation=$operation Source=$source Destination=$destination Status=$status"
}

# ============================================================
# 06. ERROR HANDLING
# ============================================================

handle_error() {
    local exit_code=$?
    local line_number="${1:-unknown}"

    log_error "Unexpected error at line $line_number (exit=$exit_code)"

    return 0
}

cleanup_temp_files() {
    if [[ -d "$TEMP_DIR" ]]; then
        find "$TEMP_DIR" -mindepth 1 -maxdepth 1 \
            -type d -mmin +1440 -exec rm -rf -- {} + 2>/dev/null || true
    fi
}

on_exit() {
    local exit_code=$?

    cleanup_temp_files

    local end_time
    end_time="$(date +%s)"

    debug "Application stopped with exit code $exit_code"
    debug "Execution time: $((end_time - START_TIME)) seconds"
}

trap 'handle_error $LINENO' ERR
trap on_exit EXIT

# ============================================================
# 07. DEPENDENCY CHECKING
# ============================================================

check_command() {
    command -v "$1" >/dev/null 2>&1
}

check_dependencies() {
    local required=(
        bash
        tar
        gzip
        sha256sum
        find
        stat
        du
        df
        awk
        sed
        grep
        date
        realpath
        mktemp
    )

    local missing=()
    local command_name

    for command_name in "${required[@]}"; do
        if ! check_command "$command_name"; then
            missing+=("$command_name")
        fi
    done

    if (( ${#missing[@]} > 0 )); then
        error "Missing required commands:"
        printf ' - %s\n' "${missing[@]}"
        return 1
    fi

    success "Required dependencies are available."
    return 0
}

check_optional_dependencies() {
    local optional=(
        gpg
        crontab
        rsync
        flock
        mail
        curl
        notify-send
    )

    echo
    info "Optional dependency status:"

    for command_name in "${optional[@]}"; do
        if check_command "$command_name"; then
            printf "  %-18s %s\n" "$command_name" "Available"
        else
            printf "  %-18s %s\n" "$command_name" "Not installed"
        fi
    done
}

# ============================================================
# 08. CONFIGURATION MANAGEMENT
# ============================================================

create_default_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        return 0
    fi

    cat > "$CONFIG_FILE" <<'CONFIG'
# Automated Backup System Configuration

RETENTION_DAYS=30
MIN_FREE_SPACE_MB=100
COMPRESSION_LEVEL=6
CHECKSUM_ALGORITHM=sha256

ENCRYPTION_ENABLED=false
NOTIFICATION_ENABLED=false
AUTO_VERIFY=true
AUTO_CLEANUP=false

EMAIL_ADDRESS=""
CONFIG
    chmod 600 "$CONFIG_FILE"
}

load_configuration() {
    create_default_config

    # Configuration file is expected to be maintained locally.
    # Only use a trusted configuration file.
    if [[ -r "$CONFIG_FILE" ]]; then
        source "$CONFIG_FILE"
    fi

    RETENTION_DAYS="${RETENTION_DAYS:-30}"
    MIN_FREE_SPACE_MB="${MIN_FREE_SPACE_MB:-100}"
    COMPRESSION_LEVEL="${COMPRESSION_LEVEL:-6}"
    CHECKSUM_ALGORITHM="${CHECKSUM_ALGORITHM:-sha256}"

    if [[ ! "$RETENTION_DAYS" =~ ^[0-9]+$ ]]; then
        RETENTION_DAYS=30
    fi

    if [[ ! "$MIN_FREE_SPACE_MB" =~ ^[0-9]+$ ]]; then
        MIN_FREE_SPACE_MB=100
    fi

    if [[ ! "$COMPRESSION_LEVEL" =~ ^[1-9]$ ]]; then
        COMPRESSION_LEVEL=6
    fi

    case "$CHECKSUM_ALGORITHM" in
        sha256) ;;
        *) CHECKSUM_ALGORITHM="sha256" ;;
    esac
}

save_configuration() {
    local temporary_file
    temporary_file="$(mktemp "$SCRIPT_DIR/config.XXXXXX")" || return 1

    cat > "$temporary_file" <<CONFIG
RETENTION_DAYS=$RETENTION_DAYS
MIN_FREE_SPACE_MB=$MIN_FREE_SPACE_MB
COMPRESSION_LEVEL=$COMPRESSION_LEVEL
CHECKSUM_ALGORITHM=$CHECKSUM_ALGORITHM
ENCRYPTION_ENABLED=$ENCRYPTION_ENABLED
NOTIFICATION_ENABLED=$NOTIFICATION_ENABLED
AUTO_VERIFY=$AUTO_VERIFY
AUTO_CLEANUP=$AUTO_CLEANUP
EMAIL_ADDRESS="$EMAIL_ADDRESS"
CONFIG

    chmod 600 "$temporary_file"
    mv -f "$temporary_file" "$CONFIG_FILE"
    success "Configuration saved."
}

# ============================================================
# 09. VALIDATION FUNCTIONS
# ============================================================

validate_source() {
    local source="$1"

    if [[ -z "$source" ]]; then
        error "Source path cannot be empty."
        return 1
    fi

    if [[ ! -e "$source" ]]; then
        error "Source path does not exist."
        return 1
    fi

    if [[ ! -r "$source" ]]; then
        error "Source path is not readable."
        return 1
    fi

    return 0
}

validate_directory() {
    local directory="$1"

    if [[ -z "$directory" ]]; then
        error "Directory path cannot be empty."
        return 1
    fi

    if [[ ! -d "$directory" ]]; then
        error "Directory does not exist."
        return 1
    fi

    if [[ ! -r "$directory" || ! -x "$directory" ]]; then
        error "Directory is not accessible."
        return 1
    fi

    return 0
}

validate_backup_archive() {
    local archive="$1"

    [[ -f "$archive" && "$archive" == *.tar.gz ]]
}

validate_number() {
    [[ "$1" =~ ^[0-9]+$ ]]
}

validate_email() {
    [[ "$1" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]
}

# ============================================================
# 10. FILE SIZE AND DISK UTILITIES
# ============================================================

get_file_size_bytes() {
    local file="$1"

    if [[ -f "$file" ]]; then
        stat -c '%s' "$file"
    elif [[ -d "$file" ]]; then
        du -sb "$file" 2>/dev/null | awk '{print $1}'
    else
        echo 0
    fi
}

format_size() {
    local bytes="${1:-0}"

    if ! validate_number "$bytes"; then
        bytes=0
    fi

    if check_command numfmt; then
        numfmt --to=iec --suffix=B "$bytes"
    else
        echo "$bytes bytes"
    fi
}

get_available_space_mb() {
    local directory="$1"

    df -Pm "$directory" | awk 'NR==2 {print $4}'
}

check_available_space() {
    local directory="$1"
    local required_mb="${2:-$MIN_FREE_SPACE_MB}"

    local available_mb
    available_mb="$(get_available_space_mb "$directory")"

    if ! validate_number "$available_mb"; then
        error "Unable to determine available disk space."
        return 1
    fi

    if (( available_mb < required_mb )); then
        error "Insufficient disk space."
        echo "Available: ${available_mb} MB"
        echo "Required: ${required_mb} MB"
        return 1
    fi

    return 0
}

# ============================================================
# 11. SOURCE AND DESTINATION SAFETY
# ============================================================

normalize_path() {
    realpath -m -- "$1"
}

check_path_relationship() {
    local source
    local destination

    source="$(normalize_path "$1")" || return 1
    destination="$(normalize_path "$2")" || return 1

    if [[ "$source" == "$destination" ]]; then
        error "Source and destination cannot be identical."
        return 1
    fi

    if [[ "$destination" == "$source/"* ]]; then
        error "Destination cannot be inside source."
        return 1
    fi

    return 0
}

validate_backup_destination() {
    local destination="$1"

    if [[ -z "$destination" ]]; then
        error "Destination is empty."
        return 1
    fi

    mkdir -p "$destination" || {
        error "Cannot create destination."
        return 1
    }

    if [[ ! -w "$destination" ]]; then
        error "Destination is not writable."
        return 1
    fi

    return 0
}

# ============================================================
# 12. LOCKING SYSTEM
# ============================================================

LOCK_FILE="$SCRIPT_DIR/.backup.lock"

acquire_lock() {
    if ! check_command flock; then
        warning "flock not installed; concurrent execution protection unavailable."
        return 0
    fi

    exec 9>"$LOCK_FILE"

    if ! flock -n 9; then
        error "Another backup operation is running."
        return 1
    fi

    return 0
}

release_lock() {
    if check_command flock; then
        flock -u 9 2>/dev/null || true
    fi
}

# ============================================================
# 13. BACKUP NAME GENERATION
# ============================================================

generate_backup_name() {
    local source="$1"
    local backup_type="${2:-full}"

    local source_name
    local timestamp

    source_name="$(basename "$source")"
    timestamp="$(date '+%Y%m%d_%H%M%S')"

    printf '%s_%s_%s.tar.gz' \
        "$backup_type" "$source_name" "$timestamp"
}

# ============================================================
# 14. CHECKSUM GENERATION
# ============================================================

generate_checksum() {
    local archive="$1"

    if [[ ! -f "$archive" ]]; then
        error "Archive does not exist."
        return 1
    fi

    sha256sum "$archive" > "$archive.sha256" || {
        error "Checksum generation failed."
        return 1
    }

    success "SHA-256 checksum generated."
}

verify_checksum() {
    local archive="$1"

    if [[ ! -f "$archive" ]]; then
        error "Archive not found."
        return 1
    fi

    if [[ ! -f "$archive.sha256" ]]; then
        error "Checksum file not found."
        return 1
    fi

    (
        cd "$(dirname "$archive")" || exit 1
        sha256sum -c "$(basename "$archive").sha256"
    )
}

# ============================================================
# 15. BACKUP MANIFEST
# ============================================================

create_manifest() {
    local archive="$1"
    local source="$2"
    local backup_type="$3"

    local manifest="$MANIFEST_DIR/$(basename "$archive").manifest"

    {
        echo "APPLICATION=$APP_NAME"
        echo "VERSION=$APP_VERSION"
        echo "ARCHIVE=$(basename "$archive")"
        echo "SOURCE=$source"
        echo "BACKUP_TYPE=$backup_type"
        echo "CREATED=$(date '+%Y-%m-%d %H:%M:%S')"
        echo "HOSTNAME=$HOSTNAME_VALUE"
        echo "USERNAME=$CURRENT_USER"
        echo "SIZE=$(get_file_size_bytes "$archive")"
        echo "CHECKSUM=SHA256"
    } > "$manifest"

    chmod 600 "$manifest"
}

show_manifest() {
    local archive="$1"
    local manifest="$MANIFEST_DIR/$(basename "$archive").manifest"

    if [[ ! -f "$manifest" ]]; then
        warning "Manifest not available."
        return 1
    fi

    echo
    print_line
    cat "$manifest"
    print_line
}

# ============================================================
# 16. BACKUP STATISTICS
# ============================================================

count_backups() {
    find "$BACKUP_DIR" -maxdepth 1 -type f \
        -name '*.tar.gz' | wc -l
}

calculate_backup_storage() {
    du -sb "$BACKUP_DIR" 2>/dev/null | awk '{print $1}'
}

show_backup_statistics() {
    local total
    local storage
    local count

    total="$(count_backups)"
    storage="$(calculate_backup_storage)"
    count="${total:-0}"
    storage="${storage:-0}"

    echo
    print_line
    echo "BACKUP STATISTICS"
    print_line
    echo "Total backups : $count"
    echo "Storage used  : $(format_size "$storage")"
    echo "Backup folder : $BACKUP_DIR"
    echo "Retention     : $RETENTION_DAYS days"
    print_line
}

# ============================================================
# 17. COMPRESSION OPTIONS
# ============================================================

select_compression_level() {
    echo
    echo "Compression level:"
    echo "1. Fast compression"
    echo "2. Balanced compression"
    echo "3. Maximum compression"

    local choice
    read -rp "Select: " choice

    case "$choice" in
        1) COMPRESSION_LEVEL=1 ;;
        2) COMPRESSION_LEVEL=6 ;;
        3) COMPRESSION_LEVEL=9 ;;
        *) warning "Invalid choice. Using level 6." ;;
    esac
}

# ============================================================
# 18. BACKUP CREATION CORE
# ============================================================

create_backup_core() {
    local source="$1"
    local destination="$2"
    local backup_type="${3:-full}"

    validate_source "$source" || return 1
    validate_backup_destination "$destination" || return 1

    source="$(realpath "$source")" || return 1
    destination="$(realpath "$destination")" || return 1

    check_path_relationship "$source" "$destination" || return 1
    check_available_space "$destination" || return 1
    acquire_lock || return 1

    local archive_name
    local archive_path
    local source_parent
    local source_name
    local compression_option

    archive_name="$(generate_backup_name "$source" "$backup_type")"
    archive_path="$destination/$archive_name"

    source_parent="$(dirname "$source")"
    source_name="$(basename "$source")"

    compression_option="-$COMPRESSION_LEVEL"

    info "Starting $backup_type backup..."
    info "Source: $source"
    info "Destination: $archive_path"

    local start_time
    local end_time
    start_time="$(date +%s)"

    if tar -czf "$archive_path" \
        -C "$source_parent" \
        -- "$source_name"; then

        end_time="$(date +%s)"

        generate_checksum "$archive_path" || {
            rm -f "$archive_path"
            release_lock
            return 1
        }

        create_manifest "$archive_path" "$source" "$backup_type"

        log_operation "$backup_type" "$source" "$archive_path" "SUCCESS"

        success "Backup completed."
        echo "Archive: $archive_path"
        echo "Size: $(format_size "$(get_file_size_bytes "$archive_path")")"
        echo "Duration: $((end_time - start_time)) seconds"

        release_lock
        return 0
    else
        error "Backup creation failed."
        log_operation "$backup_type" "$source" "$archive_path" "FAILED"

        rm -f "$archive_path" "$archive_path.sha256"
        release_lock
        return 1
    fi
}

# ============================================================
# 19. INTERACTIVE BACKUP
# ============================================================

create_backup_interactive() {
    local source
    local destination

    echo
    print_line
    echo "CREATE NEW BACKUP"
    print_line

    read -rp "Source directory: " source

    if [[ -z "$source" ]]; then
        error "Source cannot be empty."
        return 1
    fi

    read -rp "Destination directory [$BACKUP_DIR]: " destination
    destination="${destination:-$BACKUP_DIR}"

    select_compression_level

    create_backup_core "$source" "$destination" "full"
}

# ============================================================
# 20. BACKUP LISTING
# ============================================================

list_backups() {
    echo
    print_line
    echo "AVAILABLE BACKUPS"
    print_line

    local files=()
    local file
    local index=1

    while IFS= read -r -d '' file; do
        files+=("$file")
    done < <(
        find "$BACKUP_DIR" -maxdepth 1 -type f \
            -name '*.tar.gz' -print0 | sort -z
    )

    if (( ${#files[@]} == 0 )); then
        info "No backup archives found."
        return 0
    fi

    for file in "${files[@]}"; do
        printf "\n[%d] %s\n" "$index" "$(basename "$file")"
        printf "    Size: %s\n" \
            "$(format_size "$(get_file_size_bytes "$file")")"
        printf "    Date: %s\n" \
            "$(stat -c '%y' "$file")"

        if [[ -f "$file.sha256" ]]; then
            echo "    Checksum: Available"
        else
            echo "    Checksum: Missing"
        fi

        ((index++))
    done

    echo
    echo "Total backups: ${#files[@]}"
}

# ============================================================
# 21. SELECT BACKUP
# ============================================================

select_backup() {
    local files=()
    local file
    local choice

    while IFS= read -r -d '' file; do
        files+=("$file")
    done < <(
        find "$BACKUP_DIR" -maxdepth 1 -type f \
            -name '*.tar.gz' -print0 | sort -z
    )

    if (( ${#files[@]} == 0 )); then
        error "No backup available."
        return 1
    fi

    echo
    local index=1

    for file in "${files[@]}"; do
        printf "%d. %s\n" "$index" "$(basename "$file")"
        ((index++))
    done

    read -rp "Select backup number: " choice

    if ! validate_number "$choice"; then
        error "Invalid selection."
        return 1
    fi

    if (( choice < 1 || choice > ${#files[@]} )); then
        error "Selection out of range."
        return 1
    fi

    SELECTED_BACKUP="${files[$((choice - 1))]}"
    return 0
}

# ============================================================
# 22. BACKUP SEARCH
# ============================================================

search_backups() {
    local keyword

    read -rp "Enter search keyword: " keyword

    if [[ -z "$keyword" ]]; then
        error "Keyword cannot be empty."
        return 1
    fi

    echo
    print_line
    echo "SEARCH RESULTS"
    print_line

    local found=0
    local file

    while IFS= read -r -d '' file; do
        if [[ "$(basename "$file")" == *"$keyword"* ]]; then
            echo "$(basename "$file")"
            found=1
        fi
    done < <(
        find "$BACKUP_DIR" -maxdepth 1 -type f \
            -name '*.tar.gz' -print0
    )

    if (( found == 0 )); then
        info "No matching backups found."
    fi
}

# ============================================================
# 23. BACKUP DETAILS
# ============================================================

backup_details() {
    if ! select_backup; then
        return 1
    fi

    local archive="$SELECTED_BACKUP"

    echo
    print_line
    echo "BACKUP DETAILS"
    print_line

    echo "Name: $(basename "$archive")"
    echo "Path: $archive"
    echo "Size: $(format_size "$(get_file_size_bytes "$archive")")"
    echo "Created: $(stat -c '%y' "$archive")"
    echo "Permissions: $(stat -c '%A' "$archive")"

    show_manifest "$archive"

    echo
    echo "Archive contents preview:"

    tar -tzf "$archive" 2>/dev/null | head -n 20
}

# ============================================================
# 24. BACKUP INTEGRITY CHECK
# ============================================================

integrity_check() {
    if ! select_backup; then
        return 1
    fi

    local archive="$SELECTED_BACKUP"

    echo
    info "Checking backup integrity..."

    if verify_checksum "$archive"; then
        if tar -tzf "$archive" >/dev/null 2>&1; then
            success "Archive structure is readable."
            log_info "Integrity check passed: $archive"
            return 0
        else
            error "Archive structure is damaged."
            log_error "Archive structure check failed: $archive"
            return 1
        fi
    else
        error "Integrity check failed."
        log_error "Checksum check failed: $archive"
        return 1
    fi
}

# ============================================================
# END OF PART 1
# PART 2 WILL CONTINUE BELOW THIS LINE
# ============================================================

# ============================================================
# 25. SAFE ARCHIVE PATH VALIDATION
# ============================================================

validate_archive_paths() {
    local archive="$1"
    local entries
    local entry

    entries="$(tar -tzf "$archive" 2>/dev/null)" || {
        error "Unable to read archive."
        return 1
    }

    while IFS= read -r entry; do
        entry="${entry#./}"

        if [[ "$entry" == /* ||
              "$entry" == ".." ||
              "$entry" == ../* ||
              "$entry" == */../* ||
              "$entry" == */.. ]]; then
            error "Unsafe path found in archive: $entry"
            return 1
        fi
    done <<< "$entries"

    return 0
}

# ============================================================
# 26. RESTORE PREVIEW
# ============================================================

restore_preview() {
    if ! select_backup; then
        return 1
    fi

    local archive="$SELECTED_BACKUP"

    echo
    print_line
    echo "RESTORE PREVIEW"
    print_line

    echo "Archive: $(basename "$archive")"
    echo "Size: $(format_size "$(get_file_size_bytes "$archive")")"

    echo
    echo "Files inside archive:"
    tar -tzf "$archive" | head -n 50

    echo
    info "Showing maximum 50 entries."
}

# ============================================================
# 27. RESTORE BACKUP
# ============================================================

restore_backup() {
    local archive="$1"
    local destination="$2"

    if [[ -z "$archive" ]]; then
        if ! select_backup; then
            return 1
        fi
        archive="$SELECTED_BACKUP"
    fi

    if [[ ! -f "$archive" ]]; then
        error "Backup archive does not exist."
        return 1
    fi

    if [[ -z "$destination" ]]; then
        read -rp "Restore destination directory: " destination
    fi

    if [[ -z "$destination" ]]; then
        error "Restore destination cannot be empty."
        return 1
    fi

    mkdir -p "$destination" || {
        error "Cannot create restore destination."
        return 1
    }

    destination="$(realpath "$destination")" || return 1
    archive="$(realpath "$archive")" || return 1

    if ! verify_checksum "$archive"; then
        error "Checksum verification failed."
        return 1
    fi

    if ! validate_archive_paths "$archive"; then
        error "Archive contains unsafe paths."
        return 1
    fi

    echo
    print_line
    echo "RESTORE CONFIRMATION"
    print_line
    echo "Archive: $archive"
    echo "Destination: $destination"

    warning "Existing files may be overwritten."
    warning "Only restore archives from trusted sources."

    if ! ask_yes_no "Continue with restore?"; then
        info "Restore cancelled."
        return 0
    fi

    local temporary
    temporary="$(mktemp -d "$TEMP_DIR/restore.XXXXXX")" || return 1

    info "Extracting archive into temporary directory..."

    if ! tar --no-same-owner --no-same-permissions \
        -xzf "$archive" -C "$temporary"; then
        error "Archive extraction failed."
        rm -rf -- "$temporary"
        return 1
    fi

    # Reject links and special files in the extracted tree.
    if find "$temporary" \
        \( -type l -o -type b -o -type c -o -type p -o -type s \) \
        -print -quit | grep -q .; then
        error "Archive contains links or special files."
        rm -rf -- "$temporary"
        return 1
    fi

    if ask_yes_no "Copy extracted files to destination?"; then
        if cp -a "$temporary/." "$destination/"; then
            success "Restore completed successfully."
            log_operation "RESTORE" "$archive" "$destination" "SUCCESS"
        else
            error "Unable to copy restored files."
            log_operation "RESTORE" "$archive" "$destination" "FAILED"
            rm -rf -- "$temporary"
            return 1
        fi
    else
        info "Restore cancelled."
    fi

    rm -rf -- "$temporary"
}

# ============================================================
# 28. SELECTIVE RESTORE
# ============================================================

selective_restore() {
    if ! select_backup; then
        return 1
    fi

    local archive="$SELECTED_BACKUP"
    local member
    local destination

    verify_checksum "$archive" || return 1
    validate_archive_paths "$archive" || return 1

    echo
    echo "Available archive entries:"
    tar -tzf "$archive" | head -n 100

    echo
    read -rp "Enter exact archive path to restore: " member
    read -rp "Enter restore destination: " destination

    if [[ -z "$member" || -z "$destination" ]]; then
        error "Both values are required."
        return 1
    fi

    # Only accept an exact member that exists in the archive.
    if ! tar -tzf "$archive" | grep -Fxq -- "$member"; then
        error "Requested path does not exist in archive."
        return 1
    fi

    mkdir -p "$destination" || return 1

    warning "Selective extraction is intended for trusted archives."
    ask_yes_no "Extract selected item?" || return 0

    tar --no-same-owner --no-same-permissions \
        -xzf "$archive" -C "$destination" -- "$member" || {
        error "Selective restore failed."
        return 1
    }

    success "Selected item restored."
    log_operation "SELECTIVE_RESTORE" "$archive" "$destination" "SUCCESS"
}

# ============================================================
# 29. DELETE BACKUP
# ============================================================

delete_backup() {
    if ! select_backup; then
        return 1
    fi

    local archive="$SELECTED_BACKUP"

    echo
    echo "Selected: $archive"

    warning "This operation cannot be undone."

    if ! ask_yes_no "Permanently delete this backup?"; then
        info "Deletion cancelled."
        return 0
    fi

    rm -f -- "$archive" "$archive.sha256"

    rm -f -- "$MANIFEST_DIR/$(basename "$archive").manifest"

    success "Backup deleted."
    log_operation "DELETE" "$archive" "-" "SUCCESS"
}

# ============================================================
# 30. RETENTION POLICY
# ============================================================

cleanup_old_backups() {
    local days="$RETENTION_DAYS"

    read -rp "Delete backups older than how many days [$days]: " input_days
    days="${input_days:-$days}"

    if ! validate_number "$days"; then
        error "Invalid retention period."
        return 1
    fi

    echo
    info "Searching backups older than $days days..."

    local files=()
    local file

    while IFS= read -r -d '' file; do
        files+=("$file")
    done < <(
        find "$BACKUP_DIR" -maxdepth 1 -type f \
            -name '*.tar.gz' -mtime "+$days" -print0
    )

    if (( ${#files[@]} == 0 )); then
        success "No expired backups found."
        return 0
    fi

    echo "Expired backups:"
    printf ' - %s\n' "${files[@]}"

    if ! ask_yes_no "Delete ${#files[@]} expired backups?"; then
        info "Cleanup cancelled."
        return 0
    fi

    local count=0

    for file in "${files[@]}"; do
        rm -f -- "$file" "$file.sha256"
        rm -f -- "$MANIFEST_DIR/$(basename "$file").manifest"
        ((count++))
    done

    success "$count expired backup(s) removed."
    log_info "Retention cleanup removed $count backups."
}

# ============================================================
# 31. DUPLICATE BACKUP DETECTION
# ============================================================

detect_duplicates() {
    echo
    print_line
    echo "DUPLICATE BACKUP DETECTION"
    print_line

    local checksum_file
    checksum_file="$(mktemp "$TEMP_DIR/checksums.XXXXXX")" || return 1

    local file

    while IFS= read -r -d '' file; do
        if [[ -f "$file.sha256" ]]; then
            awk -v name="$(basename "$file")" \
                '{print $1, name}' "$file.sha256" >> "$checksum_file"
        fi
    done < <(
        find "$BACKUP_DIR" -maxdepth 1 -type f \
            -name '*.tar.gz' -print0
    )

    if [[ ! -s "$checksum_file" ]]; then
        info "No checksum records available."
        rm -f "$checksum_file"
        return 0
    fi

    awk '
    {
        count[$1]++
        names[$1] = names[$1] " " $2
    }
    END {
        found = 0
        for (hash in count) {
            if (count[hash] > 1) {
                print "Duplicate:", names[hash]
                found = 1
            }
        }
        if (!found) {
            print "No duplicate backups found."
        }
    }' "$checksum_file"

    rm -f "$checksum_file"
}

# ============================================================
# 32. BACKUP COMPARISON
# ============================================================

compare_backups() {
    local first
    local second

    echo "Select first backup:"
    select_backup || return 1
    first="$SELECTED_BACKUP"

    echo
    echo "Select second backup:"
    select_backup || return 1
    second="$SELECTED_BACKUP"

    echo
    print_line
    echo "BACKUP COMPARISON"
    print_line

    echo "First: $(basename "$first")"
    echo "Second: $(basename "$second")"

    echo
    echo "First size:"
    format_size "$(get_file_size_bytes "$first")"

    echo
    echo "Second size:"
    format_size "$(get_file_size_bytes "$second")"

    echo
    echo "Checksum comparison:"

    if [[ -f "$first.sha256" && -f "$second.sha256" ]]; then
        local hash1
        local hash2

        hash1="$(awk '{print $1}' "$first.sha256")"
        hash2="$(awk '{print $1}' "$second.sha256")"

        if [[ "$hash1" == "$hash2" ]]; then
            success "Both archives are identical."
        else
            info "Archives have different contents."
        fi
    else
        warning "Checksum missing for one or both archives."
    fi
}

# ============================================================
# 33. ENCRYPTION SUPPORT
# ============================================================

encrypt_backup() {
    if ! check_command gpg; then
        error "GPG is not installed."
        return 1
    fi

    if ! select_backup; then
        return 1
    fi

    local archive="$SELECTED_BACKUP"
    local output="$archive.gpg"

    if [[ -f "$output" ]]; then
        error "Encrypted output already exists."
        return 1
    fi

    warning "Use a strong passphrase and keep it safe."

    if ! gpg --symmetric --cipher-algo AES256 \
        --output "$output" "$archive"; then
        error "Encryption failed."
        rm -f "$output"
        return 1
    fi

    success "Encrypted backup created:"
    echo "$output"

    log_operation "ENCRYPT" "$archive" "$output" "SUCCESS"
}

decrypt_backup() {
    if ! check_command gpg; then
        error "GPG is not installed."
        return 1
    fi

    local encrypted

    read -rp "Encrypted archive path (.gpg): " encrypted

    if [[ ! -f "$encrypted" || "$encrypted" != *.gpg ]]; then
        error "Invalid encrypted archive."
        return 1
    fi

    local output="${encrypted%.gpg}"

    if [[ -e "$output" ]]; then
        error "Output file already exists. Refusing to overwrite."
        return 1
    fi

    if ! gpg --output "$output" --decrypt "$encrypted"; then
        error "Decryption failed."
        rm -f "$output"
        return 1
    fi

    success "Decryption completed."
    log_operation "DECRYPT" "$encrypted" "$output" "SUCCESS"
}

# ============================================================
# 34. INCREMENTAL BACKUP
# ============================================================

incremental_backup() {
    local source
    local destination

    read -rp "Source directory: " source
    read -rp "Destination directory [$BACKUP_DIR]: " destination
    destination="${destination:-$BACKUP_DIR}"

    validate_source "$source" || return 1
    validate_backup_destination "$destination" || return 1

    source="$(realpath "$source")"
    destination="$(realpath "$destination")"

    check_path_relationship "$source" "$destination" || return 1

    local snapshot="$MANIFEST_DIR/incremental_$(basename "$source").snar"
    local archive

    archive="$destination/$(generate_backup_name "$source" incremental)"

    info "Creating incremental backup..."

    if tar --listed-incremental="$snapshot" \
        -czf "$archive" \
        -C "$(dirname "$source")" \
        -- "$(basename "$source")"; then

        generate_checksum "$archive" || return 1
        create_manifest "$archive" "$source" "incremental"

        success "Incremental backup completed."
        log_operation "INCREMENTAL" "$source" "$archive" "SUCCESS"
    else
        error "Incremental backup failed."
        rm -f "$archive" "$archive.sha256"
        return 1
    fi
}

# ============================================================
# 35. DIFFERENTIAL BACKUP
# ============================================================

differential_backup() {
    local source
    local destination

    read -rp "Source directory: " source
    read -rp "Destination directory [$BACKUP_DIR]: " destination
    destination="${destination:-$BACKUP_DIR}"

    validate_source "$source" || return 1
    validate_backup_destination "$destination" || return 1

    source="$(realpath "$source")"
    destination="$(realpath "$destination")"

    check_path_relationship "$source" "$destination" || return 1

    local baseline="$MANIFEST_DIR/differential_$(basename "$source").snar"
    local working_snapshot="$TEMP_DIR/differential_$(basename "$source").snar"
    local archive

    if [[ ! -f "$baseline" ]]; then
        warning "No baseline found. Creating baseline first."

        tar --listed-incremental="$baseline" \
            -czf /dev/null \
            -C "$(dirname "$source")" \
            -- "$(basename "$source")" 2>/dev/null || {
            error "Could not create baseline."
            return 1
        }
    fi

    cp "$baseline" "$working_snapshot" || return 1

    archive="$destination/$(generate_backup_name "$source" differential)"

    info "Creating differential snapshot relative to baseline..."

    if tar --listed-incremental="$working_snapshot" \
        -czf "$archive" \
        -C "$(dirname "$source")" \
        -- "$(basename "$source")"; then

        generate_checksum "$archive" || return 1
        create_manifest "$archive" "$source" "differential"

        success "Differential backup completed."
        log_operation "DIFFERENTIAL" "$source" "$archive" "SUCCESS"
    else
        error "Differential backup failed."
        rm -f "$archive" "$archive.sha256"
        return 1
    fi

    rm -f "$working_snapshot"
}

# ============================================================
# 36. BACKUP HISTORY
# ============================================================

view_history() {
    echo
    print_line
    echo "BACKUP OPERATION HISTORY"
    print_line

    if [[ ! -s "$LOG_FILE" ]]; then
        info "No history available."
        return 0
    fi

    cat "$LOG_FILE"
}

search_history() {
    local keyword

    read -rp "Enter history search keyword: " keyword

    if [[ -z "$keyword" ]]; then
        error "Keyword cannot be empty."
        return 1
    fi

    grep -i -- "$keyword" "$LOG_FILE" || \
        info "No matching records found."
}

# ============================================================
# 37. LOG ROTATION
# ============================================================

rotate_logs() {
    local maximum_lines=5000
    local current_lines

    current_lines="$(wc -l < "$LOG_FILE")"

    if (( current_lines <= maximum_lines )); then
        success "Log rotation not required."
        return 0
    fi

    local archive="$LOG_DIR/backup_$(date '+%Y%m%d_%H%M%S').log"

    cp "$LOG_FILE" "$archive" || return 1

    tail -n "$maximum_lines" "$LOG_FILE" > "$LOG_FILE.tmp" || return 1

    mv "$LOG_FILE.tmp" "$LOG_FILE"

    success "Log file rotated."
}

# ============================================================
# 38. SYSTEM HEALTH CHECK
# ============================================================

system_health_check() {
    echo
    print_line
    echo "SYSTEM HEALTH CHECK"
    print_line

    echo "Hostname: $HOSTNAME_VALUE"
    echo "User: $CURRENT_USER"
    echo "Bash version: $BASH_VERSION"
    echo "Date: $(date)"
    echo

    echo "Backup directory:"
    if [[ -w "$BACKUP_DIR" ]]; then
        success "Writable"
    else
        error "Not writable"
    fi

    echo
    echo "Disk status:"
    df -h "$BACKUP_DIR"

    echo
    echo "Dependencies:"
    check_dependencies

    echo
    echo "Optional utilities:"
    check_optional_dependencies

    echo
    echo "Backup count: $(count_backups)"
    echo "Backup storage: $(format_size "$(calculate_backup_storage)")"
}

# ============================================================
# 39. BACKUP REPORT
# ============================================================

generate_report() {
    local report="$REPORT_DIR/report_$(date '+%Y%m%d_%H%M%S').txt"

    {
        echo "========================================"
        echo "$APP_NAME"
        echo "BACKUP SYSTEM REPORT"
        echo "========================================"
        echo
        echo "Generated: $(date)"
        echo "Hostname: $HOSTNAME_VALUE"
        echo "Username: $CURRENT_USER"
        echo
        echo "Configuration:"
        echo "Retention days: $RETENTION_DAYS"
        echo "Compression level: $COMPRESSION_LEVEL"
        echo "Encryption enabled: $ENCRYPTION_ENABLED"
        echo
        echo "Backup count: $(count_backups)"
        echo "Storage used: $(format_size "$(calculate_backup_storage)")"
        echo
        echo "Disk usage:"
        df -h "$BACKUP_DIR"
        echo
        echo "Recent operations:"
        tail -n 30 "$LOG_FILE"
        echo
        echo "========================================"
        echo "END OF REPORT"
        echo "========================================"
    } > "$report"

    success "Report generated:"
    echo "$report"
}

# ============================================================
# 40. CRON SCHEDULER
# ============================================================

add_cron_schedule() {
    if ! check_command crontab; then
        error "crontab is not installed."
        return 1
    fi

    local source
    local destination
    local schedule

    read -rp "Source directory: " source
    read -rp "Destination directory [$BACKUP_DIR]: " destination
    destination="${destination:-$BACKUP_DIR}"

    validate_source "$source" || return 1
    validate_backup_destination "$destination" || return 1

    source="$(realpath "$source")"
    destination="$(realpath "$destination")"

    check_path_relationship "$source" "$destination" || return 1

    echo
    echo "1. Daily at 2 AM"
    echo "2. Every 6 hours"
    echo "3. Every 12 hours"
    echo "4. Weekly"
    echo "5. Custom expression"

    local choice
    read -rp "Schedule choice: " choice

    case "$choice" in
        1) schedule="0 2 * * *" ;;
        2) schedule="0 */6 * * *" ;;
        3) schedule="0 */12 * * *" ;;
        4) schedule="0 2 * * 0" ;;
        5)
            read -rp "Enter 5-field cron expression: " schedule
            ;;
        *)
            error "Invalid schedule."
            return 1
            ;;
    esac

    # Basic field-count validation.
    local field_count
    field_count="$(awk '{print NF}' <<< "$schedule")"

    if [[ "$field_count" != 5 ]]; then
        error "Cron expression must contain exactly five fields."
        return 1
    fi

    local escaped_source
    local escaped_destination

    escaped_source="${source//\'/\'\\\'\'}"
    escaped_destination="${destination//\'/\'\\\'\'}"

    local cron_command
    cron_command="$schedule $SCRIPT_DIR/backup.sh --auto '$escaped_source' '$escaped_destination' # ABS_BACKUP_JOB"

    local current
    current="$(crontab -l 2>/dev/null || true)"

    {
        printf '%s\n' "$current" | grep -v 'ABS_BACKUP_JOB' || true
        printf '%s\n' "$cron_command"
    } | crontab - || {
        error "Unable to update crontab."
        return 1
    }

    success "Cron schedule installed."
    log_info "Cron schedule added: $schedule"
}

view_cron_schedule() {
    if ! check_command crontab; then
        error "crontab is not installed."
        return 1
    fi

    echo
    crontab -l 2>/dev/null || info "No cron entries configured."
}

remove_cron_schedule() {
    if ! check_command crontab; then
        error "crontab is not installed."
        return 1
    fi

    local current
    current="$(crontab -l 2>/dev/null || true)"

    {
        printf '%s\n' "$current" | grep -v 'ABS_BACKUP_JOB' || true
    } | crontab -

    success "Managed backup schedules removed."
}

# ============================================================
# 41. CONFIGURATION MENU
# ============================================================

configuration_menu() {
    while true; do
        echo
        print_line
        echo "CONFIGURATION SETTINGS"
        print_line

        echo "1. Change retention days"
        echo "2. Change minimum free disk space"
        echo "3. Change compression level"
        echo "4. Toggle encryption setting"
        echo "5. Toggle automatic verification"
        echo "6. Toggle automatic cleanup"
        echo "7. Configure email notification"
        echo "8. Save configuration"
        echo "0. Back"

        local choice
        read -rp "Choose: " choice

        case "$choice" in
            1)
                read -rp "Retention days: " RETENTION_DAYS
                if ! validate_number "$RETENTION_DAYS"; then
                    RETENTION_DAYS=30
                    error "Invalid value. Reset to 30."
                fi
                ;;
            2)
                read -rp "Minimum free MB: " MIN_FREE_SPACE_MB
                if ! validate_number "$MIN_FREE_SPACE_MB"; then
                    MIN_FREE_SPACE_MB=100
                    error "Invalid value. Reset to 100."
                fi
                ;;
            3)
                select_compression_level
                ;;
            4)
                if [[ "$ENCRYPTION_ENABLED" == true ]]; then
                    ENCRYPTION_ENABLED=false
                else
                    ENCRYPTION_ENABLED=true
                fi
                info "Encryption setting: $ENCRYPTION_ENABLED"
                ;;
            5)
                if [[ "$AUTO_VERIFY" == true ]]; then
                    AUTO_VERIFY=false
                else
                    AUTO_VERIFY=true
                fi
                info "Automatic verification: $AUTO_VERIFY"
                ;;
            6)
                if [[ "$AUTO_CLEANUP" == true ]]; then
                    AUTO_CLEANUP=false
                else
                    AUTO_CLEANUP=true
                fi
                info "Automatic cleanup: $AUTO_CLEANUP"
                ;;
            7)
                read -rp "Email address: " EMAIL_ADDRESS
                if [[ -n "$EMAIL_ADDRESS" ]] && ! validate_email "$EMAIL_ADDRESS"; then
                    error "Invalid email address."
                    EMAIL_ADDRESS=""
                fi
                ;;
            8)
                save_configuration
                ;;
            0)
                return
                ;;
            *)
                error "Invalid option."
                ;;
        esac
    done
}

# ============================================================
# 42. EMAIL NOTIFICATION
# ============================================================

send_notification() {
    local subject="$1"
    local message="$2"

    if [[ "$NOTIFICATION_ENABLED" != true ]]; then
        return 0
    fi

    if [[ -z "$EMAIL_ADDRESS" ]]; then
        warning "Email address is not configured."
        return 1
    fi

    if check_command mail; then
        printf '%s\n' "$message" | mail -s "$subject" "$EMAIL_ADDRESS"
        success "Notification sent."
    else
        warning "mail command is not installed."
        return 1
    fi
}

# ============================================================
# 43. BACKUP VERIFICATION TEST
# ============================================================

recovery_test() {
    if ! select_backup; then
        return 1
    fi

    local archive="$SELECTED_BACKUP"
    local test_dir

    test_dir="$(mktemp -d "$TEMP_DIR/recovery_test.XXXXXX")" || return 1

    info "Testing backup recovery..."

    if ! verify_checksum "$archive"; then
        error "Checksum test failed."
        rm -rf "$test_dir"
        return 1
    fi

    if ! validate_archive_paths "$archive"; then
        error "Archive path validation failed."
        rm -rf "$test_dir"
        return 1
    fi

    if tar --no-same-owner --no-same-permissions \
        -xzf "$archive" -C "$test_dir"; then

        if find "$test_dir" -type l -o -type b -o -type c -o -type p -o -type s |
            grep -q .; then
            error "Recovery test found links or special files."
            rm -rf "$test_dir"
            return 1
        fi

        success "Recovery test passed."
        log_operation "RECOVERY_TEST" "$archive" "$test_dir" "SUCCESS"
    else
        error "Recovery test failed."
        log_operation "RECOVERY_TEST" "$archive" "$test_dir" "FAILED"
        rm -rf "$test_dir"
        return 1
    fi

    rm -rf "$test_dir"
}

# ============================================================
# 44. HELP MENU
# ============================================================

show_help() {
    echo
    print_line
    echo "$APP_NAME"
    echo "Help and Usage Guide"
    print_line

    cat <<'HELP'
BACKUP OPERATIONS
-----------------
Create Full Backup:
    Creates a compressed tar.gz archive.

Create Incremental Backup:
    Stores files changed since the previous snapshot.

Create Differential Backup:
    Uses a saved baseline snapshot.

RESTORE OPERATIONS
-----------------
Restore Backup:
    Restores archive contents to a destination.

Selective Restore:
    Restores one selected archive member.

Restore Preview:
    Displays archive entries before restoration.

SECURITY
--------
SHA-256:
    Checks backup integrity.

GPG Encryption:
    Encrypts selected backup archives.

Recovery Test:
    Tests whether an archive can be extracted.

MANAGEMENT
----------
List:
    Lists backup archives.

Search:
    Searches archive filenames.

Delete:
    Deletes a selected archive.

Retention:
    Deletes old archives after confirmation.

SCHEDULING
----------
Cron:
    Creates automatic scheduled backups.

REPORTS
-------
Statistics:
    Displays total backups and storage.

Report:
    Generates a text report.

Logs:
    Stores operations and errors.

COMMAND LINE
------------
./backup.sh
    Opens interactive menu.

./backup.sh --help
    Displays help.

./backup.sh --list
    Lists backups.

./backup.sh --auto SOURCE DESTINATION
    Creates an automatic backup.

./backup.sh --verify ARCHIVE
    Verifies a backup archive.

./backup.sh --report
    Generates a report.

NOTE:
Incremental and differential archives require their
corresponding snapshots for a complete recovery chain.
This implementation does not automatically reconstruct
a multi-archive chain during restore.
HELP

    print_line
}

# ============================================================
# 45. SYSTEM INFORMATION
# ============================================================

system_information() {
    echo
    print_line
    echo "SYSTEM INFORMATION"
    print_line

    echo "Operating system:"
    if [[ -f /etc/os-release ]]; then
        grep -E '^(NAME|VERSION)=' /etc/os-release
    fi

    echo
    echo "Kernel:"
    uname -a

    echo
    echo "Hostname:"
    hostname

    echo
    echo "Current user:"
    whoami

    echo
    echo "Date:"
    date

    echo
    echo "Disk usage:"
    df -h

    echo
    echo "Memory:"
    free -h 2>/dev/null || true
}

# ============================================================
# 46. COMMAND LINE ARGUMENT HANDLER
# ============================================================

command_line_handler() {
    case "${1:-}" in
        --help|-h)
            show_help
            exit 0
            ;;
        --list)
            list_backups
            exit 0
            ;;
        --report)
            generate_report
            exit 0
            ;;
        --verify)
            if [[ -z "${2:-}" ]]; then
                error "Usage: $0 --verify ARCHIVE"
                exit 1
            fi
            verify_checksum "$2"
            exit $?
            ;;
        --auto)
            if [[ $# -ne 3 ]]; then
                error "Usage: $0 --auto SOURCE DESTINATION"
                exit 1
            fi
            create_backup_core "$2" "$3" "full"
            exit $?
            ;;
        --restore)
            if [[ -z "${2:-}" || -z "${3:-}" ]]; then
                error "Usage: $0 --restore ARCHIVE DESTINATION"
                exit 1
            fi
            restore_backup "$2" "$3"
            exit $?
            ;;
        --version)
            echo "$APP_NAME version $APP_VERSION"
            exit 0
            ;;
        "")
            return 0
            ;;
        *)
            error "Unknown option: $1"
            echo "Use --help for usage."
            exit 1
            ;;
    esac
}

# ============================================================
# 47. ADVANCED OPERATIONS MENU
# ============================================================

advanced_menu() {
    while true; do
        echo
        print_line
        echo "ADVANCED OPERATIONS"
        print_line

        echo "1. Incremental Backup"
        echo "2. Differential Backup"
        echo "3. Encrypt Backup"
        echo "4. Decrypt Backup"
        echo "5. Selective Restore"
        echo "6. Restore Preview"
        echo "7. Recovery Test"
        echo "8. Duplicate Detection"
        echo "9. Compare Backups"
        echo "10. Backup Details"
        echo "0. Back to Main Menu"

        local choice
        read -rp "Choose option: " choice

        case "$choice" in
            1) incremental_backup; pause_screen ;;
            2) differential_backup; pause_screen ;;
            3) encrypt_backup; pause_screen ;;
            4) decrypt_backup; pause_screen ;;
            5) selective_restore; pause_screen ;;
            6) restore_preview; pause_screen ;;
            7) recovery_test; pause_screen ;;
            8) detect_duplicates; pause_screen ;;
            9) compare_backups; pause_screen ;;
            10) backup_details; pause_screen ;;
            0) return ;;
            *) error "Invalid option."; pause_screen ;;
        esac
    done
}

# ============================================================
# 48. REPORTS AND LOGS MENU
# ============================================================

reports_menu() {
    while true; do
        echo
        print_line
        echo "REPORTS AND LOG MANAGEMENT"
        print_line

        echo "1. View Backup History"
        echo "2. Search Backup History"
        echo "3. Generate Report"
        echo "4. View Backup Statistics"
        echo "5. Rotate Logs"
        echo "6. System Health Check"
        echo "7. System Information"
        echo "0. Back"

        local choice
        read -rp "Choose option: " choice

        case "$choice" in
            1) view_history; pause_screen ;;
            2) search_history; pause_screen ;;
            3) generate_report; pause_screen ;;
            4) show_backup_statistics; pause_screen ;;
            5) rotate_logs; pause_screen ;;
            6) system_health_check; pause_screen ;;
            7) system_information; pause_screen ;;
            0) return ;;
            *) error "Invalid option."; pause_screen ;;
        esac
    done
}

# ============================================================
# 49. SCHEDULING MENU
# ============================================================

scheduling_menu() {
    while true; do
        echo
        print_line
        echo "AUTOMATIC BACKUP SCHEDULER"
        print_line

        echo "1. Add Cron Schedule"
        echo "2. View Cron Schedule"
        echo "3. Remove Managed Schedule"
        echo "0. Back"

        local choice
        read -rp "Choose option: " choice

        case "$choice" in
            1) add_cron_schedule; pause_screen ;;
            2) view_cron_schedule; pause_screen ;;
            3) remove_cron_schedule; pause_screen ;;
            0) return ;;
            *) error "Invalid option."; pause_screen ;;
        esac
    done
}

# ============================================================
# 50. MAIN MENU
# ============================================================

main_menu() {
    while true; do
        print_header

        echo "1.  Create Full Backup"
        echo "2.  Restore Backup"
        echo "3.  List Backups"
        echo "4.  Search Backups"
        echo "5.  Delete Backup"
        echo "6.  Cleanup Old Backups"
        echo "7.  Verify Backup Integrity"
        echo "8.  Advanced Operations"
        echo "9.  Backup History and Reports"
        echo "10. Automatic Scheduling"
        echo "11. Configuration Settings"
        echo "12. Disk Information"
        echo "13. System Health Check"
        echo "14. Help"
        echo "0.  Exit"

        echo
        read -rp "Enter your choice: " choice

        case "$choice" in
            1)
                create_backup_interactive
                pause_screen
                ;;
            2)
                restore_backup
                pause_screen
                ;;
            3)
                list_backups
                pause_screen
                ;;
            4)
                search_backups
                pause_screen
                ;;
            5)
                delete_backup
                pause_screen
                ;;
            6)
                cleanup_old_backups
                pause_screen
                ;;
            7)
                integrity_check
                pause_screen
                ;;
            8)
                advanced_menu
                ;;
            9)
                reports_menu
                ;;
            10)
                scheduling_menu
                ;;
            11)
                configuration_menu
                ;;
            12)
                disk_information
                pause_screen
                ;;
            13)
                system_health_check
                pause_screen
                ;;
            14)
                show_help
                pause_screen
                ;;
            0)
                echo
                success "Thank you for using $APP_NAME."
                exit 0
                ;;
            *)
                error "Invalid menu option."
                pause_screen
                ;;
        esac
    done
}

# ============================================================
# 51. DISK INFORMATION
# ============================================================

disk_information() {
    echo
    print_line
    echo "DISK SPACE INFORMATION"
    print_line

    echo "Backup directory: $BACKUP_DIR"
    echo

    df -h "$BACKUP_DIR"

    echo
    echo "Backup storage usage:"
    du -sh "$BACKUP_DIR"

    echo
    echo "Free space:"
    get_available_space_mb "$BACKUP_DIR"
    echo "MB"
}

# ============================================================
# 52. APPLICATION INITIALIZATION
# ============================================================

initialize_application() {
    initialize_directories
    load_configuration
    check_dependencies || warning "Some required dependencies are missing."
    log_info "Application started. Version=$APP_VERSION"
}

# ============================================================
# 53. APPLICATION ENTRY POINT
# ============================================================

main() {
    initialize_application

    # Handle command-line arguments before opening the menu.
    if [[ $# -gt 0 ]]; then
        command_line_handler "$@"
        return $?
    fi

    main_menu
}

main "$@"

# ============================================================
# END OF AUTOMATED BACKUP AND RECOVERY SYSTEM
# ============================================================
