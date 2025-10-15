#!/bin/bash

#################################################
# GeoNode PDF Migration - Export Volumes
# Step 2: Export Docker volumes to tar archive
#################################################

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Load configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/../config/migration.conf"

if [ -f "$CONFIG_FILE" ]; then
    source "$CONFIG_FILE"
else
    echo -e "${RED}Error: Configuration file not found${NC}"
    exit 1
fi

# Load variables from previous step
BACKUP_DIRS=$(find /tmp -maxdepth 1 -type d -name "geonode_backup_*" 2>/dev/null | sort -r)
LATEST_BACKUP=$(echo "$BACKUP_DIRS" | head -1)

if [ -n "$LATEST_BACKUP" ] && [ -f "$LATEST_BACKUP/migration_vars.sh" ]; then
    source "$LATEST_BACKUP/migration_vars.sh"
    echo -e "${GREEN}Loaded variables from: $LATEST_BACKUP${NC}"
else
    echo -e "${YELLOW}Warning: Previous preparation data not found${NC}"
    echo "Using configuration file values only"
fi

echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}GeoNode PDF Migration - Volume Export${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""

print_step() {
    echo -e "${YELLOW}>>> $1${NC}"
}

print_success() {
    echo -e "${GREEN}✓ $1${NC}"
}

print_error() {
    echo -e "${RED}✗ $1${NC}"
}

# Set export directory
EXPORT_DIR="${EXPORT_DIR:-/tmp/geonode_export_$(date +%Y%m%d_%H%M%S)}"
mkdir -p "$EXPORT_DIR"

echo "Export directory: $EXPORT_DIR"
echo ""

# Maintenance mode option
print_step "Step 1: Checking maintenance mode"
read -p "Put GeoNode in maintenance mode? (recommended) [y/N]: " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    print_step "Stopping Django container..."
    docker-compose stop django 2>/dev/null || docker stop "$OLD_CONTAINER_NAME" || true
    print_success "Django container stopped"
    MAINTENANCE_MODE=true
else
    echo "Continuing with live system (not recommended for production)"
    MAINTENANCE_MODE=false
fi

# Identify volume
print_step "Step 2: Identifying Docker volume"
if [ -n "$OLD_DOCKER_VOLUME" ]; then
    VOLUME_NAME="$OLD_DOCKER_VOLUME"
    echo "Using configured volume: $VOLUME_NAME"
else
    # Try to auto-detect
    VOLUME_NAME=$(docker volume ls --format "{{.Name}}" | grep -i "upload" | head -1)
    if [ -z "$VOLUME_NAME" ]; then
        print_error "Could not identify volume. Please set OLD_DOCKER_VOLUME in config"
        exit 1
    fi
    echo "Auto-detected volume: $VOLUME_NAME"
fi

# Verify volume exists
if ! docker volume inspect "$VOLUME_NAME" &>/dev/null; then
    print_error "Volume $VOLUME_NAME does not exist"
    docker volume ls
    exit 1
fi
print_success "Volume verified"

# Get volume size
print_step "Step 3: Calculating volume size"
VOLUME_SIZE=$(docker run --rm -v "$VOLUME_NAME:/data:ro" alpine du -sh /data | cut -f1)
echo "Volume size: $VOLUME_SIZE"

# Check available disk space
AVAILABLE_SPACE=$(df -h "$EXPORT_DIR" | tail -1 | awk '{print $4}')
echo "Available space: $AVAILABLE_SPACE"
echo -e "${YELLOW}Ensure you have at least 2x the volume size available${NC}"

read -p "Continue with export? [y/N]: " -n 1 -r
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Export cancelled"
    exit 0
fi

# Export volume
print_step "Step 4: Exporting volume (this may take a while...)"
ARCHIVE_NAME="geonode_uploaded_$(date +%Y%m%d_%H%M%S).tar.gz"
ARCHIVE_PATH="$EXPORT_DIR/$ARCHIVE_NAME"

echo "Creating archive: $ARCHIVE_NAME"
echo "This may take several minutes for large volumes..."

# Show progress
docker run --rm \
    -v "$VOLUME_NAME:/data:ro" \
    -v "$EXPORT_DIR:/backup" \
    alpine sh -c "
        tar czf /backup/$ARCHIVE_NAME -C /data . && \
        echo 'Archive created successfully'
    "

if [ $? -eq 0 ]; then
    print_success "Volume exported successfully"
else
    print_error "Export failed"
    exit 1
fi

# Verify archive
print_step "Step 5: Verifying archive"
if [ -f "$ARCHIVE_PATH" ]; then
    ARCHIVE_SIZE=$(du -sh "$ARCHIVE_PATH" | cut -f1)
    echo "Archive size: $ARCHIVE_SIZE"
    
    # Test archive integrity
    if tar -tzf "$ARCHIVE_PATH" >/dev/null 2>&1; then
        print_success "Archive integrity verified"
    else
        print_error "Archive is corrupted"
        exit 1
    fi
    
    # Count files in archive
    FILE_COUNT=$(tar -tzf "$ARCHIVE_PATH" | wc -l)
    echo "Files in archive: $FILE_COUNT"
else
    print_error "Archive file not found"
    exit 1
fi

# Generate checksum
print_step "Step 6: Generating checksum"
MD5_FILE="$EXPORT_DIR/${ARCHIVE_NAME}.md5"
md5sum "$ARCHIVE_PATH" > "$MD5_FILE"
print_success "Checksum saved to $MD5_FILE"

# Create manifest file
print_step "Step 7: Creating manifest"
MANIFEST_FILE="$EXPORT_DIR/manifest.txt"

cat > "$MANIFEST_FILE" << EOF
========================================
GeoNode Volume Export Manifest
========================================
Export Date: $(date)
Source Server: ${OLD_SERVER_IP:-localhost}
Volume Name: $VOLUME_NAME
Container: ${OLD_CONTAINER_NAME:-N/A}

Archive Information:
- Filename: $ARCHIVE_NAME
- Size: $ARCHIVE_SIZE
- Files: $FILE_COUNT
- MD5: $(cat $MD5_FILE | cut -d' ' -f1)

Export Location: $EXPORT_DIR

Next Steps:
1. Transfer archive to new server
2. Verify checksum after transfer
3. Run 03_transfer_files.sh or 04_import_to_new_server.sh
========================================
EOF

cat "$MANIFEST_FILE"

# Restart Django if it was stopped
if [ "$MAINTENANCE_MODE" = true ]; then
    print_step "Step 8: Restarting Django container"
    read -p "Restart Django container now? [Y/n]: " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Nn]$ ]]; then
        docker-compose start django 2>/dev/null || docker start "$OLD_CONTAINER_NAME" || true
        print_success "Django container restarted"
    fi
fi

# Summary
echo ""
echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}Export Complete!${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""
echo -e "${BLUE}Export Summary:${NC}"
echo "- Archive: $ARCHIVE_PATH"
echo "- Size: $ARCHIVE_SIZE"
echo "- Files: $FILE_COUNT"
echo "- Checksum: $MD5_FILE"
echo "- Manifest: $MANIFEST_FILE"
echo ""
echo -e "${YELLOW}Next steps:${NC}"
echo "1. Transfer the archive to new server:"
echo "   scp $ARCHIVE_PATH user@new-server:/tmp/"
echo "   scp $MD5_FILE user@new-server:/tmp/"
echo ""
echo "2. Or run the transfer script:"
echo "   ./scripts/03_transfer_files.sh"
echo ""