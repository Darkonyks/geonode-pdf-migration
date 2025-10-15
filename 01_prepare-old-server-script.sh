#!/bin/bash

#################################################
# GeoNode PDF Migration - Prepare Old Server
# Step 1: Analyze and prepare old server for migration
#################################################

set -e  # Exit on error

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Load configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/../config/migration.conf"

if [ -f "$CONFIG_FILE" ]; then
    source "$CONFIG_FILE"
else
    echo -e "${RED}Error: Configuration file not found at $CONFIG_FILE${NC}"
    echo "Please copy migration.conf.example to migration.conf and configure it."
    exit 1
fi

echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}GeoNode PDF Migration - Old Server Preparation${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""

# Function to print step
print_step() {
    echo -e "${YELLOW}>>> $1${NC}"
}

# Function to print success
print_success() {
    echo -e "${GREEN}✓ $1${NC}"
}

# Function to print error
print_error() {
    echo -e "${RED}✗ $1${NC}"
}

# Check if running on old server
print_step "Step 1: Checking environment"
if [ -z "$OLD_CONTAINER_NAME" ]; then
    print_error "OLD_CONTAINER_NAME not set in configuration"
    exit 1
fi

# Check Docker is installed
if ! command -v docker &> /dev/null; then
    print_error "Docker is not installed"
    exit 1
fi
print_success "Docker is installed"

# Check if container exists
if ! docker ps -a | grep -q "$OLD_CONTAINER_NAME"; then
    print_error "Container $OLD_CONTAINER_NAME not found"
    echo "Available containers:"
    docker ps -a --format "table {{.Names}}\t{{.Status}}"
    exit 1
fi
print_success "Container $OLD_CONTAINER_NAME found"

# Check if container is running
if ! docker ps | grep -q "$OLD_CONTAINER_NAME"; then
    print_error "Container $OLD_CONTAINER_NAME is not running"
    exit 1
fi
print_success "Container is running"

# Analyze uploaded files
print_step "Step 2: Analyzing uploaded files"

# Find upload directory
UPLOAD_PATH=$(docker exec "$OLD_CONTAINER_NAME" find /usr/src -type d -name "uploaded" 2>/dev/null | head -1)
if [ -z "$UPLOAD_PATH" ]; then
    UPLOAD_PATH="/usr/src/geonode/geonode/uploaded"
    echo "Using default path: $UPLOAD_PATH"
fi

# Count PDF files
PDF_COUNT=$(docker exec "$OLD_CONTAINER_NAME" find "$UPLOAD_PATH/documents" -type f -name "*.pdf" 2>/dev/null | wc -l)
echo "PDF files found: $PDF_COUNT"

# Calculate total size
TOTAL_SIZE=$(docker exec "$OLD_CONTAINER_NAME" du -sh "$UPLOAD_PATH/documents" 2>/dev/null | cut -f1)
echo "Total size: $TOTAL_SIZE"

# Check for special characters in filenames
print_step "Step 3: Checking for special characters in filenames"
SPECIAL_CHARS=$(docker exec "$OLD_CONTAINER_NAME" find "$UPLOAD_PATH/documents" -type f | grep -E "[^a-zA-Z0-9._/-]" | wc -l)
if [ "$SPECIAL_CHARS" -gt 0 ]; then
    echo -e "${YELLOW}Warning: Found $SPECIAL_CHARS files with special characters${NC}"
    echo "Creating list of problematic files..."
    docker exec "$OLD_CONTAINER_NAME" find "$UPLOAD_PATH/documents" -type f | grep -E "[^a-zA-Z0-9._/-]" > /tmp/special_chars_files.txt
    echo "List saved to /tmp/special_chars_files.txt"
else
    print_success "No special characters found in filenames"
fi

# Identify Docker volume
print_step "Step 4: Identifying Docker volume"
VOLUME_NAME=$(docker inspect "$OLD_CONTAINER_NAME" --format '{{range .Mounts}}{{if eq .Destination "'$UPLOAD_PATH'"}}{{.Name}}{{end}}{{end}}')
if [ -z "$VOLUME_NAME" ]; then
    echo "Checking for bind mounts..."
    VOLUME_PATH=$(docker inspect "$OLD_CONTAINER_NAME" --format '{{range .Mounts}}{{if eq .Destination "'$UPLOAD_PATH'"}}{{.Source}}{{end}}{{end}}')
    if [ -n "$VOLUME_PATH" ]; then
        echo "Found bind mount at: $VOLUME_PATH"
        VOLUME_NAME="bind_mount"
    else
        print_error "Could not identify volume or bind mount for uploaded files"
        exit 1
    fi
else
    echo "Volume name: $VOLUME_NAME"
fi

# Database analysis
print_step "Step 5: Analyzing database"
DB_CONTAINER=$(docker-compose ps -q db 2>/dev/null || docker ps --filter "name=db" --filter "name=postgres" -q | head -1)

if [ -n "$DB_CONTAINER" ]; then
    DOC_COUNT=$(docker exec "$DB_CONTAINER" psql -U postgres -d geonode -t -c "SELECT COUNT(*) FROM documents_document;" 2>/dev/null | xargs)
    echo "Documents in database: $DOC_COUNT"
    
    if [ "$PDF_COUNT" -ne "$DOC_COUNT" ]; then
        echo -e "${YELLOW}Warning: File count ($PDF_COUNT) differs from database count ($DOC_COUNT)${NC}"
    else
        print_success "File count matches database count"
    fi
else
    echo -e "${YELLOW}Warning: Database container not found, skipping database analysis${NC}"
fi

# Create backup directory
print_step "Step 6: Creating backup directory"
BACKUP_DIR="/tmp/geonode_backup_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$BACKUP_DIR"
echo "Backup directory: $BACKUP_DIR"

# Export document metadata
print_step "Step 7: Exporting document metadata"
if [ -n "$DB_CONTAINER" ]; then
    docker exec "$DB_CONTAINER" psql -U postgres geonode -c "
        COPY (
            SELECT 
                d.id,
                r.uuid,
                r.title,
                d.doc_file,
                r.owner_id,
                r.created,
                r.last_updated
            FROM documents_document d
            JOIN base_resourcebase r ON d.resourcebase_ptr_id = r.id
            ORDER BY d.id
        ) TO STDOUT WITH CSV HEADER
    " > "$BACKUP_DIR/document_metadata.csv" 2>/dev/null || true
    
    if [ -f "$BACKUP_DIR/document_metadata.csv" ]; then
        print_success "Metadata exported to $BACKUP_DIR/document_metadata.csv"
    else
        print_error "Failed to export metadata"
    fi
else
    echo -e "${YELLOW}Skipping metadata export (database not found)${NC}"
fi

# Generate migration report
print_step "Step 8: Generating preparation report"
REPORT_FILE="$BACKUP_DIR/preparation_report.txt"

cat > "$REPORT_FILE" << EOF
========================================
GeoNode Migration Preparation Report
========================================
Date: $(date)
Server: $OLD_SERVER_IP

Container Information:
- Container name: $OLD_CONTAINER_NAME
- Container status: Running
- Upload path: $UPLOAD_PATH
- Volume/Mount: $VOLUME_NAME

File Statistics:
- PDF files: $PDF_COUNT
- Total size: $TOTAL_SIZE
- Files with special chars: $SPECIAL_CHARS

Database Statistics:
- Documents in DB: $DOC_COUNT
- Count match: $([ "$PDF_COUNT" -eq "$DOC_COUNT" ] && echo "Yes" || echo "No")

Backup Location:
- Directory: $BACKUP_DIR
- Metadata: document_metadata.csv

Next Steps:
1. Review this report
2. Fix any warnings if present
3. Run 02_export_volumes.sh
========================================
EOF

cat "$REPORT_FILE"

# Save configuration for next scripts
cat > "$BACKUP_DIR/migration_vars.sh" << EOF
# Auto-generated migration variables
export OLD_CONTAINER_NAME="$OLD_CONTAINER_NAME"
export OLD_VOLUME_NAME="$VOLUME_NAME"
export OLD_UPLOAD_PATH="$UPLOAD_PATH"
export PDF_COUNT="$PDF_COUNT"
export BACKUP_DIR="$BACKUP_DIR"
export MIGRATION_DATE="$(date +%Y%m%d_%H%M%S)"
EOF

print_success "Preparation complete!"
echo ""
echo -e "${GREEN}Summary:${NC}"
echo "- Found $PDF_COUNT PDF files ($TOTAL_SIZE)"
echo "- Backup directory: $BACKUP_DIR"
echo "- Report saved: $REPORT_FILE"
echo ""
echo -e "${YELLOW}Next step: Run 02_export_volumes.sh${NC}"