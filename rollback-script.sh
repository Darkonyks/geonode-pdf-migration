#!/bin/bash

#################################################
# GeoNode PDF Migration - Rollback Utility
# Reverts migration if issues occur
#################################################

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${RED}============================================${NC}"
echo -e "${RED}GeoNode Migration ROLLBACK${NC}"
echo -e "${RED}============================================${NC}"
echo ""
echo -e "${YELLOW}WARNING: This will restore the previous state${NC}"
echo -e "${YELLOW}Any changes made after migration will be lost${NC}"
echo ""

# Load configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/../../config/migration.conf"

if [ -f "$CONFIG_FILE" ]; then
    source "$CONFIG_FILE"
fi

print_step() {
    echo -e "${YELLOW}>>> $1${NC}"
}

print_success() {
    echo -e "${GREEN}✓ $1${NC}"
}

print_error() {
    echo -e "${RED}✗ $1${NC}"
}

# Find backup
print_step "Looking for backup..."

BACKUP_DIRS=$(find /tmp -maxdepth 1 -type d -name "geonode_backup_before_import_*" 2>/dev/null | sort -r)
LATEST_BACKUP=$(echo "$BACKUP_DIRS" | head -1)

if [ -z "$LATEST_BACKUP" ]; then
    print_error "No backup found!"
    echo "Cannot rollback without backup."
    echo ""
    echo "Available backups:"
    find /tmp /backup -name "geonode_backup*" -type d 2>/dev/null || echo "None found"
    echo ""
    read -p "Enter backup directory path (or press Ctrl+C to cancel): " LATEST_BACKUP
    
    if [ ! -d "$LATEST_BACKUP" ]; then
        print_error "Invalid backup directory"
        exit 1
    fi
fi

BACKUP_ARCHIVE="$LATEST_BACKUP/existing_data.tar.gz"

if [ ! -f "$BACKUP_ARCHIVE" ]; then
    print_error "Backup archive not found: $BACKUP_ARCHIVE"
    exit 1
fi

echo "Found backup: $LATEST_BACKUP"
BACKUP_SIZE=$(du -sh "$BACKUP_ARCHIVE" | cut -f1)
echo "Backup size: $BACKUP_SIZE"
echo "Backup date: $(date -r "$BACKUP_ARCHIVE" 2>/dev/null || stat -c %y "$BACKUP_ARCHIVE")"
echo ""

# Confirm
echo -e "${RED}This will:${NC}"
echo "1. Stop the Django container"
echo "2. Remove current uploaded files"
echo "3. Restore files from backup"
echo "4. Restart the Django container"
echo ""
echo -e "${YELLOW}Make sure you have read the rollback documentation${NC}"
echo ""
read -p "Are you absolutely sure you want to rollback? (type 'yes' to confirm): " CONFIRM

if [ "$CONFIRM" != "yes" ]; then
    echo "Rollback cancelled"
    exit 0
fi

# Identify container and volume
CONTAINER_NAME="${NEW_CONTAINER_NAME:-$(docker ps --format '{{.Names}}' | grep -i django | head -1)}"
if [ -z "$CONTAINER_NAME" ]; then
    print_error "Could not find Django container"
    exit 1
fi

VOLUME_NAME="${NEW_DOCKER_VOLUME:-$(docker inspect $CONTAINER_NAME | grep -A5 '"Type": "volume"' | grep '"Name"' | grep -i upload | cut -d'"' -f4 | head -1)}"
if [ -z "$VOLUME_NAME" ]; then
    print_error "Could not find upload volume"
    exit 1
fi

echo ""
echo "Container: $CONTAINER_NAME"
echo "Volume: $VOLUME_NAME"
echo ""

# Create pre-rollback backup
print_step "Creating pre-rollback backup (just in case)..."
PRE_ROLLBACK_BACKUP="/tmp/pre_rollback_backup_$(date +%Y%m%d_%H%M%S).tar.gz"

docker run --rm \
    -v "$VOLUME_NAME:/source:ro" \
    -v /tmp:/backup \
    alpine tar czf "/backup/$(basename $PRE_ROLLBACK_BACKUP)" -C /source . 2>/dev/null || true

if [ -f "$PRE_ROLLBACK_BACKUP" ]; then
    print_success "Pre-rollback backup created: $PRE_ROLLBACK_BACKUP"
else
    echo "Warning: Could not create pre-rollback backup"
fi

# Stop container
print_step "Stopping Django container..."
docker stop "$CONTAINER_NAME"
print_success "Container stopped"

# Remove current data
print_step "Removing current data..."
docker run --rm \
    -v "$VOLUME_NAME:/data" \
    alpine sh -c "rm -rf /data/* /data/.*[!.] 2>/dev/null || true"
print_success "Current data removed"

# Restore backup
print_step "Restoring backup..."
docker run --rm \
    -v "$VOLUME_NAME:/data" \
    -v "$LATEST_BACKUP:/backup:ro" \
    alpine tar xzf /backup/existing_data.tar.gz -C /data

if [ $? -eq 0 ]; then
    print_success "Backup restored"
else
    print_error "Failed to restore backup"
    echo "Attempting to restore pre-rollback backup..."
    
    docker run --rm \
        -v "$VOLUME_NAME:/data" \
        -v /tmp:/backup:ro \
        alpine tar xzf "/backup/$(basename $PRE_ROLLBACK_BACKUP)" -C /data
    
    exit 1
fi

# Fix permissions
print_step "Fixing permissions..."
docker run --rm \
    -v "$VOLUME_NAME:/data" \
    alpine chown -R 1000:1000 /data 2>/dev/null || true
print_success "Permissions fixed"

# Start container
print_step "Starting Django container..."
docker start "$CONTAINER_NAME"

# Wait for container to be ready
echo "Waiting for container to start..."
sleep 5

if docker ps | grep -q "$CONTAINER_NAME"; then
    print_success "Container started successfully"
else
    print_error "Container failed to start"
    echo "Check logs: docker logs $CONTAINER_NAME"
    exit 1
fi

# Verify rollback
print_step "Verifying rollback..."
FILE_COUNT=$(docker run --rm -v "$VOLUME_NAME:/data:ro" alpine find /data -type f -name "*.pdf" 2>/dev/null | wc -l)
echo "PDF files after rollback: $FILE_COUNT"

# Create rollback report
REPORT_FILE="/tmp/rollback_report_$(date +%Y%m%d_%H%M%S).txt"

cat > "$REPORT_FILE" << EOF
========================================
GeoNode Rollback Report
========================================
Rollback Date: $(date)
Container: $CONTAINER_NAME
Volume: $VOLUME_NAME

Backup Information:
- Backup directory: $LATEST_BACKUP
- Backup size: $BACKUP_SIZE
- Files restored: $FILE_COUNT

Pre-rollback backup: $PRE_ROLLBACK_BACKUP

Status: SUCCESS

Next Steps:
1. Verify application functionality
2. Check document access in UI
3. Review what went wrong
4. Plan next migration attempt

Logs:
- Container logs: docker logs $CONTAINER_NAME
- Rollback report: $REPORT_FILE
========================================
EOF

cat "$REPORT_FILE"

echo ""
echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}Rollback Complete${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""
echo -e "${GREEN}System has been restored to pre-migration state${NC}"
echo ""
echo -e "${YELLOW}Next steps:${NC}"
echo "1. Test the application"
echo "2. Review logs: docker logs $CONTAINER_NAME"
echo "3. Investigate what went wrong"
echo "4. Fix issues before next migration attempt"
echo ""
echo "Pre-rollback backup (if needed): $PRE_ROLLBACK_BACKUP"
echo ""