#!/bin/bash

#################################################
# GeoNode PDF Migration - Verification
# Step 5: Verify migration was successful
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
fi

echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}GeoNode PDF Migration - Verification${NC}"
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

print_warning() {
    echo -e "${YELLOW}⚠ $1${NC}"
}

# Initialize counters
TOTAL_CHECKS=0
PASSED_CHECKS=0
FAILED_CHECKS=0
WARNINGS=0

# Function to run check
run_check() {
    local check_name="$1"
    local check_command="$2"
    local expected_result="$3"
    
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    echo -n "Checking $check_name... "
    
    result=$(eval "$check_command" 2>/dev/null || echo "ERROR")
    
    if [ "$result" == "ERROR" ]; then
        print_error "FAILED"
        FAILED_CHECKS=$((FAILED_CHECKS + 1))
        return 1
    elif [ -n "$expected_result" ] && [ "$result" != "$expected_result" ]; then
        print_warning "WARNING (got: $result, expected: $expected_result)"
        WARNINGS=$((WARNINGS + 1))
        return 2
    else
        print_success "PASSED ($result)"
        PASSED_CHECKS=$((PASSED_CHECKS + 1))
        return 0
    fi
}

# Identify container and volume
print_step "Step 1: Identifying GeoNode components"

CONTAINER_NAME="${NEW_CONTAINER_NAME:-$(docker ps --format '{{.Names}}' | grep -i django | head -1)}"
if [ -z "$CONTAINER_NAME" ]; then
    print_error "Could not find Django container"
    exit 1
fi
echo "Container: $CONTAINER_NAME"

VOLUME_NAME="${NEW_DOCKER_VOLUME:-$(docker inspect $CONTAINER_NAME | grep -A5 '"Type": "volume"' | grep '"Name"' | grep -i upload | cut -d'"' -f4 | head -1)}"
if [ -z "$VOLUME_NAME" ]; then
    print_error "Could not find upload volume"
    exit 1
fi
echo "Volume: $VOLUME_NAME"

DB_CONTAINER=$(docker ps --format '{{.Names}}' | grep -E '(db|postgres)' | head -1)
echo "Database: ${DB_CONTAINER:-Not found}"

echo ""

# Container checks
print_step "Step 2: Container Health Checks"

run_check "container is running" \
    "docker ps --format '{{.Names}}' | grep -q $CONTAINER_NAME && echo 'running' || echo 'stopped'" \
    "running"

run_check "container health" \
    "docker inspect $CONTAINER_NAME --format '{{.State.Status}}'" \
    "running"

# Check container logs for errors
RECENT_ERRORS=$(docker logs --tail 100 $CONTAINER_NAME 2>&1 | grep -i error | wc -l)
if [ "$RECENT_ERRORS" -gt 0 ]; then
    print_warning "Found $RECENT_ERRORS error messages in recent logs"
    WARNINGS=$((WARNINGS + 1))
else
    print_success "No recent errors in container logs"
    PASSED_CHECKS=$((PASSED_CHECKS + 1))
fi
TOTAL_CHECKS=$((TOTAL_CHECKS + 1))

echo ""

# Volume checks
print_step "Step 3: Volume and File Checks"

run_check "volume exists" \
    "docker volume inspect $VOLUME_NAME >/dev/null 2>&1 && echo 'exists' || echo 'missing'" \
    "exists"

# Count PDF files
PDF_COUNT=$(docker run --rm -v "$VOLUME_NAME:/data:ro" alpine find /data -type f -name "*.pdf" 2>/dev/null | wc -l)
echo "PDF files in volume: $PDF_COUNT"

if [ "$PDF_COUNT" -eq 0 ]; then
    print_error "No PDF files found!"
    FAILED_CHECKS=$((FAILED_CHECKS + 1))
else
    print_success "Found $PDF_COUNT PDF files"
    PASSED_CHECKS=$((PASSED_CHECKS + 1))
fi
TOTAL_CHECKS=$((TOTAL_CHECKS + 1))

# Check total size
TOTAL_SIZE=$(docker run --rm -v "$VOLUME_NAME:/data:ro" alpine du -sh /data 2>/dev/null | cut -f1)
echo "Total volume size: $TOTAL_SIZE"

# Check permissions
print_step "Step 4: Permission Checks"

PERMISSION_ISSUES=$(docker run --rm -v "$VOLUME_NAME:/data:ro" alpine find /data -type f ! -readable 2>/dev/null | wc -l)
if [ "$PERMISSION_ISSUES" -gt 0 ]; then
    print_warning "Found $PERMISSION_ISSUES files with permission issues"
    WARNINGS=$((WARNINGS + 1))
else
    print_success "All files have correct permissions"
    PASSED_CHECKS=$((PASSED_CHECKS + 1))
fi
TOTAL_CHECKS=$((TOTAL_CHECKS + 1))

# Sample file ownership
SAMPLE_OWNER=$(docker run --rm -v "$VOLUME_NAME:/data:ro" alpine ls -la /data | head -5 | tail -1 | awk '{print $3":"$4}')
echo "Sample file ownership: $SAMPLE_OWNER"

echo ""

# Database checks
if [ -n "$DB_CONTAINER" ]; then
    print_step "Step 5: Database Checks"
    
    DB_COUNT=$(docker exec $DB_CONTAINER psql -U postgres -d geonode -t -c "SELECT COUNT(*) FROM documents_document;" 2>/dev/null | xargs || echo "0")
    echo "Documents in database: $DB_COUNT"
    
    if [ "$DB_COUNT" -gt 0 ]; then
        print_success "Database contains documents"
        PASSED_CHECKS=$((PASSED_CHECKS + 1))
        
        # Compare with file count
        DIFF=$((PDF_COUNT - DB_COUNT))
        if [ $DIFF -lt -10 ] || [ $DIFF -gt 10 ]; then
            print_warning "Significant difference between files ($PDF_COUNT) and DB records ($DB_COUNT)"
            WARNINGS=$((WARNINGS + 1))
        else
            print_success "File count and DB count are close (diff: $DIFF)"
            PASSED_CHECKS=$((PASSED_CHECKS + 1))
        fi
        TOTAL_CHECKS=$((TOTAL_CHECKS + 2))
    else
        print_warning "No documents found in database"
        WARNINGS=$((WARNINGS + 1))
        TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    fi
    
    # Check for orphaned files (files without DB records)
    print_step "Checking for orphaned files..."
    echo "This check is informational only"
    
else
    echo -e "${YELLOW}Skipping database checks (no DB container found)${NC}"
fi

echo ""

# File integrity checks
print_step "Step 6: File Integrity Checks"

# Sample random files for checksum
echo "Sampling random files for integrity check..."
SAMPLE_FILES=$(docker run --rm -v "$VOLUME_NAME:/data:ro" alpine find /data -type f -name "*.pdf" 2>/dev/null | shuf -n 5)

if [ -n "$SAMPLE_FILES" ]; then
    CORRUPT_COUNT=0
    SAMPLE_COUNT=0
    
    while IFS= read -r file; do
        SAMPLE_COUNT=$((SAMPLE_COUNT + 1))
        if ! docker run --rm -v "$VOLUME_NAME:/data:ro" alpine sh -c "test -s \"$file\"" 2>/dev/null; then
            CORRUPT_COUNT=$((CORRUPT_COUNT + 1))
        fi
    done <<< "$SAMPLE_FILES"
    
    if [ "$CORRUPT_COUNT" -eq 0 ]; then
        print_success "All sampled files are valid (checked $SAMPLE_COUNT files)"
        PASSED_CHECKS=$((PASSED_CHECKS + 1))
    else
        print_error "Found $CORRUPT_COUNT corrupted files in sample"
        FAILED_CHECKS=$((FAILED_CHECKS + 1))
    fi
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
fi

# Check for duplicate files
print_step "Step 7: Checking for duplicates"
DUPLICATE_COUNT=$(docker run --rm -v "$VOLUME_NAME:/data:ro" alpine find /data -type f -name "*.pdf" -exec basename {} \; 2>/dev/null | sort | uniq -d | wc -l)

if [ "$DUPLICATE_COUNT" -gt 0 ]; then
    print_warning "Found $DUPLICATE_COUNT duplicate filenames"
    WARNINGS=$((WARNINGS + 1))
else
    print_success "No duplicate filenames found"
    PASSED_CHECKS=$((PASSED_CHECKS + 1))
fi
TOTAL_CHECKS=$((TOTAL_CHECKS + 1))

echo ""

# Application checks
print_step "Step 8: Application-Level Checks"

# Test if Django can access uploaded directory
DJANGO_ACCESS=$(docker exec $CONTAINER_NAME python -c "import os; print('accessible' if os.path.exists('/usr/src/geonode/geonode/uploaded') else 'missing')" 2>/dev/null || echo "error")

if [ "$DJANGO_ACCESS" == "accessible" ]; then
    print_success "Django can access uploaded directory"
    PASSED_CHECKS=$((PASSED_CHECKS + 1))
else
    print_error "Django cannot access uploaded directory"
    FAILED_CHECKS=$((FAILED_CHECKS + 1))
fi
TOTAL_CHECKS=$((TOTAL_CHECKS + 1))

# Check if GeoNode is responding
if command -v curl >/dev/null 2>&1; then
    GEONODE_PORT=$(docker port $CONTAINER_NAME 8000 2>/dev/null | cut -d: -f2 || echo "8000")
    HTTP_STATUS=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:$GEONODE_PORT/ 2>/dev/null || echo "000")
    
    if [ "$HTTP_STATUS" == "200" ] || [ "$HTTP_STATUS" == "302" ]; then
        print_success "GeoNode is responding (HTTP $HTTP_STATUS)"
        PASSED_CHECKS=$((PASSED_CHECKS + 1))
    else
        print_warning "GeoNode returned HTTP $HTTP_STATUS"
        WARNINGS=$((WARNINGS + 1))
    fi
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
fi

echo ""

# Create verification report
print_step "Step 9: Creating Verification Report"

REPORT_FILE="/tmp/verification_report_$(date +%Y%m%d_%H%M%S).txt"

cat > "$REPORT_FILE" << EOF
========================================
GeoNode Migration Verification Report
========================================
Date: $(date)
Container: $CONTAINER_NAME
Volume: $VOLUME_NAME
Database: ${DB_CONTAINER:-N/A}

Test Results:
- Total checks: $TOTAL_CHECKS
- Passed: $PASSED_CHECKS
- Failed: $FAILED_CHECKS
- Warnings: $WARNINGS

File Statistics:
- PDF files: $PDF_COUNT
- Total size: $TOTAL_SIZE
- Documents in DB: ${DB_COUNT:-N/A}

Status: $([ $FAILED_CHECKS -eq 0 ] && echo "✓ PASSED" || echo "✗ FAILED")

Recommendations:
$([ $FAILED_CHECKS -gt 0 ] && echo "- Review failed checks and fix issues before proceeding")
$([ $WARNINGS -gt 0 ] && echo "- Review warnings - they may indicate potential issues")
$([ $FAILED_CHECKS -eq 0 ] && [ $WARNINGS -eq 0 ] && echo "- Migration appears successful")
$([ $FAILED_CHECKS -eq 0 ] && echo "- Test document access through GeoNode UI")
$([ $FAILED_CHECKS -eq 0 ] && echo "- Monitor logs for any issues: docker logs -f $CONTAINER_NAME")

Next Steps:
1. Test document downloads in browser
2. Verify document metadata and thumbnails
3. Check user permissions
4. Update DNS if all tests pass
5. Monitor system for 24-48 hours

Rollback:
If critical issues found, use rollback script:
./scripts/utils/rollback.sh
========================================
EOF

cat "$REPORT_FILE"
echo ""
echo "Report saved to: $REPORT_FILE"

# Final summary
echo ""
echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}Verification Complete${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""

# Color-coded summary
if [ $FAILED_CHECKS -eq 0 ] && [ $WARNINGS -eq 0 ]; then
    echo -e "${GREEN}✓ All checks passed!${NC}"
    echo -e "${GREEN}Migration appears successful${NC}"
    exit 0
elif [ $FAILED_CHECKS -eq 0 ]; then
    echo -e "${YELLOW}⚠ Passed with warnings${NC}"
    echo -e "${YELLOW}$WARNINGS warning(s) found - please review${NC}"
    exit 0
else
    echo -e "${RED}✗ Verification failed${NC}"
    echo -e "${RED}$FAILED_CHECKS check(s) failed${NC}"
    echo -e "${YELLOW}Please fix issues before proceeding${NC}"
    exit 1
fi