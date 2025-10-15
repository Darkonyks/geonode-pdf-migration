#!/bin/bash
#################################################
# GeoNode PDF Migration Configuration
# Copy this file to migration.conf and customize
#################################################

# OLD SERVER CONFIGURATION
# ========================

# Old server IP or hostname
OLD_SERVER_IP="192.168.1.100"

# SSH user on old server
OLD_SERVER_USER="admin"

# Old GeoNode Docker container name
# Find with: docker ps | grep geonode
OLD_CONTAINER_NAME="geonode32_django_1"

# Old Docker volume name for uploaded files
# Find with: docker volume ls | grep upload
OLD_DOCKER_VOLUME="geonode32_uploaded"

# Old GeoNode version (for documentation)
OLD_GEONODE_VERSION="3.2"


# NEW SERVER CONFIGURATION
# ========================

# New server IP or hostname
NEW_SERVER_IP="192.168.1.200"

# SSH user on new server
NEW_SERVER_USER="admin"

# New GeoNode Docker container name
NEW_CONTAINER_NAME="geonode44_django_1"

# New Docker volume name for uploaded files
NEW_DOCKER_VOLUME="geonode44_uploaded"

# New GeoNode version (for documentation)
NEW_GEONODE_VERSION="4.4.x"


# MIGRATION SETTINGS
# ==================

# Transfer method: rsync, scp, or volume_export
# rsync - recommended, can resume if interrupted
# scp - simple but cannot resume
# volume_export - for same host or when direct transfer not possible
TRANSFER_METHOD="rsync"

# Directory for exports on old server
EXPORT_DIR="/tmp/geonode_export"

# Directory for backups (both servers)
BACKUP_DIR="/backup/geonode"

# Enable maintenance mode during migration
MAINTENANCE_MODE="yes"

# Verify checksums after transfer
VERIFY_CHECKSUMS="yes"

# Number of sample files to verify (for integrity check)
SAMPLE_SIZE=10


# DATABASE CONFIGURATION (optional)
# ==================================
# Only needed if migrating database separately

# Old database container
OLD_DB_CONTAINER="geonode32_db_1"

# New database container
NEW_DB_CONTAINER="geonode44_db_1"

# Database name
DB_NAME="geonode"

# Database user
DB_USER="postgres"


# ADVANCED SETTINGS
# =================

# Rsync options (if using rsync)
RSYNC_OPTS="-avz --progress"

# Split file size (if using split method, in GB)
SPLIT_SIZE="1G"

# Compress archives
COMPRESS="yes"

# Keep backup after successful migration
KEEP_BACKUP="yes"

# Log level (debug, info, warning, error)
LOG_LEVEL="info"

# Log file location
LOG_FILE="/tmp/geonode_migration.log"


# NOTIFICATION SETTINGS (optional)
# =================================

# Send email notifications
SEND_NOTIFICATIONS="no"

# Email address for notifications
NOTIFICATION_EMAIL="admin@example.com"

# Slack webhook URL (optional)
SLACK_WEBHOOK_URL=""


# CUSTOM PATHS (if different from defaults)
# ==========================================

# Custom upload path in container (if not default)
# Default: /usr/src/geonode/geonode/uploaded
# CUSTOM_UPLOAD_PATH="/custom/path/to/uploaded"

# Custom media root (if configured differently)
# CUSTOM_MEDIA_ROOT="/custom/media"


# NOTES
# =====
# - All paths should be absolute
# - Ensure SSH keys are set up between servers
# - Test configuration with: ./scripts/01_prepare_old_server.sh
# - Keep this file secure (contains server information)