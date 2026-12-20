# Automated Backup System

A menu-driven Bash backup system for creating, restoring, verifying, and managing backups.

## Features
- Create full, incremental, and differential backups
- Restore backups with selective restore and restore preview
- Encrypt and decrypt backups
- Verify backup integrity
- Search, list, compare, and delete backups
- Duplicate detection and recovery test
- Cleanup old backups based on retention settings
- Backup history, statistics, and report generation
- Automatic scheduling with cron
- System health check and system information
- Configurable compression, encryption, verification, cleanup, and email notification

## How to Run
chmod +x backup.sh
./backup.sh

## Project Structure
- backup.sh - Main program
- backup.conf - Configuration file
- config/ - Configuration files
- backups/ - Created backups
- logs/ - Log files
- manifests/ - Backup manifests
- reports/ - Generated reports
- restored/ - Restored files

## Requirements
- Bash
- tar
- gzip
- sha256sum
