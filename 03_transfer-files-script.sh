#!/bin/bash

#################################################
# GeoNode PDF Migration - Transfer Files
# Step 3: Transfer archive to new server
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

echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}GeoNode PDF Migration - File Transfer${NC}"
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

# Check configuration
if [ -z "$NEW_SERVER_IP" ] || [ -z "$NEW_SERVER_USER" ]; then
    print_error "NEW_SERVER_IP and NEW_SERVER_USER must be set in configuration"
    exit 1
fi

# Find latest export
print_step "Step 1: Finding export archive"
EXPORT_DIRS=$(find /tmp -maxdepth 1 -type d -name "geonode_export_*" 2>/dev/null | sort -r)
LATEST_EXPORT=$(echo "$EXPORT_DIRS" | head -1)

if [ -z "$LATEST_EXPORT" ]; then
    print_error "No export directory found. Run 02_export_volumes.sh first"
    exit 1
fi

ARCHIVE_FILE=$(find "$LATEST_EXPORT" -name "geonode_uploaded_*.tar.gz" | head -1)
MD5_FILE="${ARCHIVE_FILE}.md5"

if [ ! -f "$ARCHIVE_FILE" ]; then
    print_error "Archive file not found in $LATEST_EXPORT"
    exit 1
fi

echo "Found archive: $ARCHIVE_FILE"
ARCHIVE_SIZE=$(du -sh "$ARCHIVE_FILE" | cut -f1)
echo "Size: $ARCHIVE_SIZE"

# Check SSH connectivity
print_step "Step 2: Testing SSH connection"
if ssh -o ConnectTimeout=5 -o BatchMode=yes "$NEW_SERVER_USER@$NEW_SERVER_IP" exit 2>/dev/null; then
    print_success "SSH connection successful"
else
    print_error "Cannot connect to $NEW_SERVER_USER@$NEW_SERVER_IP"
    echo "Please ensure:"
    echo "1. SSH key is set up (ssh-copy-id $NEW_SERVER_USER@$NEW_SERVER_IP)"
    echo "2. Server is reachable"
    echo "3. Firewall allows SSH"
    exit 1
fi

# Check disk space on remote server
print_step "Step 3: Checking remote disk space"
REMOTE_SPACE=$(ssh "$NEW_SERVER_USER@$NEW_SERVER_IP" "df -h /tmp | tail -1 | awk '{print \$4}'")
echo "Available space on remote: $REMOTE_SPACE"
echo -e "${YELLOW}Ensure remote has enough space for archive${NC}"

# Select transfer method
print_step "Step 4: Selecting transfer method"
echo "Available methods:"
echo "1. rsync (recommended - can resume)"
echo "2. scp (simple but cannot resume)"
echo "3. split and transfer (for very large files)"
echo ""
read -p "Select method [1-3]: " -n 1 -r METHOD
echo ""

case $METHOD in
    1)
        # Rsync transfer
        print_step "Transferring with rsync..."
        rsync -avz --progress \
            "$ARCHIVE_FILE" \
            "$NEW_SERVER_USER@$NEW_SERVER_IP:/tmp/"
        
        if [ -f "$MD5_FILE" ]; then
            rsync -avz --progress \
                "$MD5_FILE" \
                "$NEW_SERVER_USER@$NEW_SERVER_IP:/tmp/"
        fi
        
        TRANSFER_METHOD="rsync"
        ;;
    
    2)
        # SCP transfer
        print_step "Transferring with scp..."
        scp -C "$ARCHIVE_FILE" "$NEW_SERVER_USER@$NEW_SERVER_IP:/tmp/"
        
        if [ -f "$MD5_FILE" ]; then
            scp -C "$MD5_FILE" "$NEW_SERVER_USER@$NEW_SERVER_IP:/tmp/"
        fi
        
        TRANSFER_METHOD="scp"
        ;;
    
    3)
        # Split and transfer
        print_step "Splitting archive..."
        SPLIT_DIR="/tmp/geonode_split_$(date +%Y%m%d_%H%M%S)"
        mkdir -p "$SPLIT_DIR"
        
        # Split into 1GB chunks
        split -b 1G "$ARCHIVE_FILE" "$SPLIT_DIR/archive_part_"
        
        print_step "Transferring parts..."
        rsync -avz --progress \
            "$SPLIT_DIR/" \
            "$NEW_SERVER_USER@$NEW_SERVER_IP:/tmp/geonode_parts/"
        
        ARCHIVE_NAME=$(basename "$ARCHIVE_FILE")
        
        # Send reassembly script
        ssh "$NEW_SERVER_USER@$NEW_SERVER_IP" "cat > /tmp/reassemble.sh" << EOF
#!/bin/bash
cat /tmp/geonode_parts/archive_part_* > /tmp/$ARCHIVE_NAME
echo "Archive reassembled"
EOF
        
        ssh "$NEW_SERVER_USER@$NEW_SERVER_IP" "chmod +x /tmp/reassemble.sh && /tmp/reassemble.sh"
        
        TRANSFER_METHOD="split"
        ;;
    
    *)
        print_error "Invalid method selected"
        exit 1
        ;;
esac

if [ $? -eq 0 ]; then
    print_success "Transfer completed"
else
    print_error "Transfer failed"
    exit 1
fi

# Verify transfer
print_step "Step 5: Verifying transfer"
ARCHIVE_NAME=$(basename "$ARCHIVE_FILE")
REMOTE_SIZE=$(ssh "$NEW_SERVER_USER@$NEW_SERVER_IP" "du -sh /tmp/$ARCHIVE_NAME 2>/dev/null | cut -f1" || echo "N/A")
echo "Remote file size: $REMOTE_SIZE"

# Verify checksum if available
if [ -f "$MD5_FILE" ]; then
    print_step "Step 6: Verifying checksum"
    LOCAL_MD5=$(cat "$MD5_FILE" | cut -d' ' -f1)
    REMOTE_MD5=$(ssh "$NEW_SERVER_USER@$NEW_SERVER_IP" "md5sum /tmp/$ARCHIVE_NAME 2>/dev/null | cut -d' ' -f1" || echo "")
    
    if [ "$LOCAL_MD5" == "$REMOTE_MD5" ]; then
        print_success "Checksum verified - file transferred correctly"
    else
        print_error "Checksum mismatch!"
        echo "Local:  $LOCAL_MD5"
        echo "Remote: $REMOTE_MD5"
        exit 1
    fi
else
    echo -e "${YELLOW}No checksum file found, skipping verification${NC}"
fi

# Create transfer report
print_step "Step 7: Creating transfer report"
REPORT_FILE="$LATEST_EXPORT/transfer_report.txt"

cat > "$REPORT_FILE" << EOF
========================================
GeoNode Transfer Report
========================================
Transfer Date: $(date)
Method: $TRANSFER_METHOD

Source:
- Server: ${OLD_SERVER_IP:-localhost}
- File: $ARCHIVE_FILE
- Size: $ARCHIVE_SIZE

Destination:
- Server: $NEW_SERVER_IP
- User: $NEW_SERVER_USER
- Location: /tmp/$ARCHIVE_NAME
- Size: $REMOTE_SIZE

Verification:
- Checksum: $([ "$LOCAL_MD5" == "$REMOTE_MD5" ] && echo "PASS" || echo "SKIP")

Next Steps:
1. Login to new server
2. Run 04_import_to_new_server.sh
========================================
EOF

cat "$REPORT_FILE"

# Summary
echo ""
echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}Transfer Complete!${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""
echo -e "${BLUE}Transfer Summary:${NC}"
echo "- Archive transferred: $ARCHIVE_NAME"
echo "- Remote location: /tmp/$ARCHIVE_NAME"
echo "- Method: $TRANSFER_METHOD"
echo "- Verification: $([ -n "$REMOTE_MD5" ] && echo "PASSED" || echo "SKIPPED")"
echo ""
echo -e "${YELLOW}Next steps:${NC}"
echo "1. Login to new server:"
echo "   ssh $NEW_SERVER_USER@$NEW_SERVER_IP"
echo ""
echo "2. Run import script:"
echo "   ./scripts/04_import_to_new_server.sh"
echo ""