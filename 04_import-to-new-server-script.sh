#!/bin/bash

#################################################
# GeoNode PDF Migration - Import to New Server
# Step 4: Import archive into new GeoNode instance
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
    echo -e "${YELLOW}Warning: Configuration file not found, using defaults${NC}"
fi

echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}GeoNode PDF Migration - Import${NC}"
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

# Find archive in /tmp
print_step "Step 1: Locating archive"
ARCHIVE_FILE=$(find /tmp -maxdepth 1 -name "geonode_uploaded_*.tar.gz" 2>/dev/null | sort -r | head -1)

if [ -z "$ARCHIVE_FILE" ]; then
    print_error "No archive found in /tmp"
    echo "Please ensure the archive has been transferred to this server"
    ls -lh /tmp/*.tar.gz 2>/dev/null || echo "No .tar.gz files in /tmp"
    exit 1
fi

echo "Found archive: $ARCHIVE_FILE"
ARCHIVE_SIZE=$(du -sh "$ARCHIVE_FILE" | cut -f1)
echo "Size: $ARCHIVE_SIZE"

# Verify archive integrity
print_step "Step 2: Verifying archive integrity"
if tar -tzf "$ARCHIVE_FILE" >/dev/null 2>&1; then
    print_success "Archive is valid"
    FILE_COUNT=$(tar -tzf "$ARCHIVE_FILE" | wc -l)
    echo "Files in archive: $FILE_COUNT"
else
    print_error "Archive is corrupted or invalid"
    exit 1
fi

# Check for checksum file
MD5_FILE="${ARCHIVE_FILE}.md5"
if [ -f "$MD5_FILE" ]; then
    print_step "Verifying checksum..."
    EXPECTED_MD5=$(cat "$MD5_FILE" | cut -d' ' -f1)
    ACTUAL_MD5=$(md5sum "$ARCHIVE_FILE" | cut -d' ' -f1)
    
    if [ "$EXPECTED_MD5" == "$ACTUAL_MD5" ]; then
        print_success "Checksum verified"
    else
        print_error "Checksum mismatch!"
        echo "Expected: $EXPECTED_MD5"
        echo "Actual:   $ACTUAL_MD5"
        read -p "Continue anyway? [y/N]: " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            exit 1
        fi
    fi
fi

# Identify new GeoNode container and volume
print_step "Step 3: Identifying GeoNode container"

if [ -n "$NEW_CONTAINER_NAME" ]; then
    CONTAINER_NAME="$NEW_CONTAINER_NAME"
else
    # Try to auto-detect Django container
    CONTAINER_NAME=$(docker ps --format "{{.Names}}" | grep -i "django" | head -1)
fi

if [ -z "$CONTAINER_NAME" ]; then
    print_error "Could not identify Django container"
    echo "Running containers:"
    docker ps --format "table {{.Names}}\t{{.Image}}\t{{.Status}}"
    echo ""
    read -p "Enter container name: " CONTAINER_NAME
fi

if ! docker ps | grep -q "$CONTAINER_NAME"; then
    print_error "Container $CONTAINER_NAME is not running"
    exit 1
fi
print_success "Container found: $CONTAINER_NAME"

# Identify upload volume
print_step "Step 4: Identifying upload volume"

if [ -n "$NEW_DOCKER_VOLUME" ]; then
    VOLUME_NAME="$NEW_DOCKER_VOLUME"
else
    # Try to auto-detect
    VOLUME_NAME=$(docker inspect "$CONTAINER_NAME" | grep -A5 '"Type": "volume"' | grep '"Name"' | grep -i "upload" | cut -d'"' -f4 | head -1)
fi

if [ -z "$VOLUME_NAME" ]; then
    echo "Could not auto-detect volume"
    echo "Available volumes:"
    docker volume ls
    echo ""
    read -p "Enter volume name: " VOLUME_NAME
fi

if ! docker volume inspect "$VOLUME_NAME" &>/dev/null; then
    print_error "Volume $VOLUME_NAME does not exist"
    exit 1
fi
print_success "Volume found: $VOLUME_NAME"

# Stop Django container
print_step "Step 5: Stopping Django container"
read -p "Stop container $CONTAINER_NAME? (recommended) [Y/n]: " -n 1 -r
echo
if [[ ! $REPLY =~ ^[Nn]$ ]]; then
    docker stop "$CONTAINER_NAME"
    print_success "Container stopped"
    CONTAINER_STOPPED=true
else
    echo "Continuing with container running (not recommended)"
    CONTAINER_STOPPED=false
fi

# Backup existing data
print_step "Step 6: Backing up existing data"
BACKUP_DIR="/tmp/geonode_backup_before_import_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$BACKUP_DIR"

docker run --rm \
    -v "$VOLUME_NAME:/source:ro" \
    -v "$BACKUP_DIR:/backup" \
    alpine tar czf "/backup/existing_data.tar.gz" -C /source . 2>/dev/null || echo "No existing data to backup"

if [ -f "$BACKUP_DIR/existing_data.tar.gz" ]; then
    BACKUP_SIZE=$(du -sh "$BACKUP_DIR/existing_data.tar.gz" | cut -f1)
    print_success "Existing data backed up ($BACKUP_SIZE)"
    echo "Backup location: $BACKUP_DIR/existing_data.tar.gz"
else
    echo "No existing data found (new installation)"
fi

# Import data
print_step "Step 7: Importing data to volume"
echo "This may take several minutes..."

docker run --rm \
    -v "$VOLUME_NAME:/data" \
    -v "$(dirname $ARCHIVE_FILE):/archive:ro" \
    alpine sh -c "
        echo 'Extracting archive...'
        tar xzf /archive/$(basename $ARCHIVE_FILE) -C /data
        echo 'Setting permissions...'
        chown -R 1000:1000 /data 2>/dev/null || true
        echo 'Import complete'
    "

if [ $? -eq 0 ]; then
    print_success "Data imported successfully"
else
    print_error "Import failed"
    
    if [ -f "$BACKUP_DIR/existing_data.tar.gz" ]; then
        echo "Restoring backup..."
        docker run --rm \
            -v "$VOLUME_NAME:/data" \
            -v "$BACKUP_DIR:/backup:ro" \
            alpine tar xzf /backup/existing_data.tar.gz -C /data
        echo "Backup restored"
    fi
    
    exit 1
fi

# Verify import
print_step "Step 8: Verifying import"
IMPORTED_COUNT=$(docker run --rm -v "$VOLUME_NAME:/data:ro" alpine find /data -type f -name "*.pdf" 2>/dev/null | wc -l)
echo "PDF files imported: $IMPORTED_COUNT"

if [ "$IMPORTED_COUNT" -eq 0 ]; then
    print_error "No PDF files found after import!"
    exit 1
fi

# Check permissions
print_step "Step 9: Checking permissions"
docker run --rm -v "$VOLUME_NAME:/data:ro" alpine ls -la /data | head -10

# Restart container
if [ "$CONTAINER_STOPPED" = true ]; then
    print_step "Step 10: Starting Django container"
    docker start "$CONTAINER_NAME"
    print_success "Container started"
    
    # Wait for container to be ready
    echo "Waiting for container to be ready..."
    sleep 10
    
    # Check if container is running
    if docker ps | grep -q "$CONTAINER_NAME"; then
        print_success "Container is running"
    else
        print_error "Container failed to start"
        echo "Check logs: docker logs $CONTAINER_NAME"
    fi
fi

# Create import report
print_step "Step 11: Creating import report"
REPORT_FILE="/tmp/import_report_$(date +%Y%m%d_%H%M%S).txt"

cat > "$REPORT_FILE" << EOF
========================================
GeoNode Import Report
========================================
Import Date: $(date)
Server: ${NEW_SERVER_IP:-localhost}

Container: $CONTAINER_NAME
Volume: $VOLUME_NAME

Archive Information:
- File: $ARCHIVE_FILE
- Size: $ARCHIVE_SIZE
- Files in archive: $FILE_COUNT

Import Results:
- PDF files imported: $IMPORTED_COUNT
- Backup created: $BACKUP_DIR

Next Steps:
1. Verify files are accessible in GeoNode UI
2. Run 05_verify_migration.sh
3. Test document downloads
4. Check logs: docker logs $CONTAINER_NAME

Rollback Instructions:
If issues occur, restore backup with:
docker stop $CONTAINER_NAME
docker run --rm -v $VOLUME_NAME:/data -v $BACKUP_DIR:/backup:ro \\
  alpine tar xzf /backup/existing_data.tar.gz -C /data
docker start $CONTAINER_NAME
========================================
EOF

cat "$REPORT_FILE"

# Summary
echo ""
echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}Import Complete!${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""
echo -e "${BLUE}Import Summary:${NC}"
echo "- Files imported: $IMPORTED_COUNT"
echo "- Container: $CONTAINER_NAME"
echo "- Volume: $VOLUME_NAME"
echo "- Backup: $BACKUP_DIR"
echo ""
echo -e "${YELLOW}Next steps:${NC}"
echo "1. Verify migration: ./scripts/05_verify_migration.sh"
echo "2. Test GeoNode UI"
echo "3. Check document access"
echo ""
echo -e "${YELLOW}Rollback available at: $BACKUP_DIR${NC}"
echo ""