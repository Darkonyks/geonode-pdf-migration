# GeoNode PDF Migration - Detailed Guide

Complete guide for migrating PDF documents from GeoNode 3.2 to GeoNode 4.4.x

## 📑 Table of Contents

1. [Pre-Migration](#pre-migration)
2. [Migration Methods](#migration-methods)
3. [Step-by-Step Process](#step-by-step-process)
4. [Verification and Testing](#verification-and-testing)
5. [Post-Migration](#post-migration)
6. [Rollback Plan](#rollback-plan)

---

## Pre-Migration

### 1.1 Check Current State (Old Server)

```bash
# Login to old server
ssh user@old-server-ip

# Check Docker containers
docker ps | grep geonode

# Identify volume with PDF files
docker volume ls | grep -E "(upload|media|document)"

# Check number of files
docker exec CONTAINER_NAME find /usr/src/geonode/geonode/uploaded/documents -type f -name "*.pdf" | wc -l

# Check total size
docker exec CONTAINER_NAME du -sh /usr/src/geonode/geonode/uploaded/documents
```

**Expected output:**
```
sremgas-geonode_uploaded
~8000 PDF files
~15-20 GB total
```

### 1.2 Backup Before Migration

**⚠️ CRITICAL: Create backups before any changes!**

```bash
# 1. Database backup
docker exec geonode_db pg_dump -U postgres geonode > backup_geonode_$(date +%Y%m%d).sql

# 2. PDF files backup (to safe location)
docker run --rm \
  -v OLD_VOLUME_NAME:/source:ro \
  -v /backup:/backup \
  alpine tar czf /backup/geonode_pdfs_$(date +%Y%m%d).tar.gz -C /source .

# 3. Metadata tables backup (documents related only)
docker exec geonode_db pg_dump -U postgres -t base_resourcebase -t documents_document geonode > backup_documents_metadata_$(date +%Y%m%d).sql
```

### 1.3 Analyze PDF Structure

```bash
# Check folder structure
docker exec CONTAINER_NAME tree -L 3 /usr/src/geonode/geonode/uploaded/documents | head -50

# List file extensions
docker exec CONTAINER_NAME find /usr/src/geonode/geonode/uploaded/documents -type f -exec basename {} \; | sed 's/.*\.//' | sort | uniq -c

# Check files with special characters in names
docker exec CONTAINER_NAME find /usr/src/geonode/geonode/uploaded/documents -type f | grep -E "[^a-zA-Z0-9._/-]"
```

### 1.4 Database Analysis

```bash
# Export document list with metadata
docker exec geonode_db psql -U postgres geonode -c "
  SELECT 
    d.id,
    r.uuid,
    r.title,
    d.doc_file,
    r.owner_id,
    r.date_created
  FROM documents_document d
  JOIN base_resourcebase r ON d.resourcebase_ptr_id = r.id
  ORDER BY d.id;
" > document_metadata_export.csv

# Check number of documents in database
docker exec geonode_db psql -U postgres geonode -c "SELECT COUNT(*) FROM documents_document;"
```

---

## Migration Methods

### Method 1: Docker Volume Export/Import (Recommended for same hosting)

**Advantages:**
- Preserves all permissions and metadata
- Fastest for local transfers
- No SSH issues

**Steps:**
```bash
# OLD SERVER
# 1. Export volume to tar archive
docker run --rm \
  -v OLD_VOLUME:/data:ro \
  -v $(pwd):/backup \
  alpine tar czf /backup/geonode_uploaded.tar.gz -C /data .

# 2. Transfer file to new server (scp, rsync, or physical transfer)
scp geonode_uploaded.tar.gz user@new-server:/tmp/

# NEW SERVER
# 3. Import to new volume
docker run --rm \
  -v NEW_VOLUME:/data \
  -v /tmp:/backup \
  alpine tar xzf /backup/geonode_uploaded.tar.gz -C /data

# 4. Check permissions
docker run --rm -v NEW_VOLUME:/data alpine ls -la /data | head -20
```

### Method 2: Rsync over SSH (Recommended for different hosting)

**Advantages:**
- Can resume transfer if interrupted
- Faster than SCP
- Can sync incrementally

**Steps:**
```bash
# Create temporary mount point on both servers
# OLD SERVER
mkdir -p /tmp/geonode_old_upload
docker run -d --name temp_export \
  -v OLD_VOLUME:/data:ro \
  -v /tmp/geonode_old_upload:/export \
  alpine cp -rp /data/. /export/

# Wait for completion
docker wait temp_export
docker rm temp_export

# NEW SERVER
mkdir -p /tmp/geonode_new_upload

# Rsync transfer (from old to new server)
rsync -avz --progress \
  user@old-server:/tmp/geonode_old_upload/ \
  /tmp/geonode_new_upload/

# Import to Docker volume
docker run --rm \
  -v NEW_VOLUME:/data \
  -v /tmp/geonode_new_upload:/source \
  alpine cp -rp /source/. /data/
```

### Method 3: Direct Container Copy (For smaller files)

```bash
# 1. On old server - copy from container to host
docker cp OLD_CONTAINER:/usr/src/geonode/geonode/uploaded/documents /tmp/documents_backup

# 2. Transfer to new server
rsync -avz --progress /tmp/documents_backup/ user@new-server:/tmp/documents_backup/

# 3. On new server - copy to container
docker cp /tmp/documents_backup/. NEW_CONTAINER:/usr/src/geonode/geonode/uploaded/documents/
```

---

## Step-by-Step Process

### Phase 1: Preparation (Day 1 - Before Migration)

#### 1.1 Check Prerequisites

```bash
# New server - check Docker installation
docker --version  # Minimum 20.10+
docker-compose --version  # Minimum 1.29+

# Check disk space
df -h /var/lib/docker  # Need minimum 2x size of PDFs

# Check network connectivity between servers
ping old-server-ip
ssh user@old-server-ip "echo OK"
```

#### 1.2 Setup New GeoNode 4.4.x

If not already installed, see main README for installation.

```bash
# Check that GeoNode 4.4.x is up and running
docker-compose ps

# Identify upload volume
docker volume ls | grep upload
docker volume inspect VOLUME_NAME
```

#### 1.3 Create Migration User

```bash
# On both servers - create temporary user for migration
sudo useradd -m -s /bin/bash migration
sudo usermod -aG docker migration

# Generate SSH keys
sudo -u migration ssh-keygen -t rsa -b 4096 -N "" -f /home/migration/.ssh/id_rsa

# Copy public key to other server
sudo -u migration ssh-copy-id migration@other-server-ip
```

### Phase 2: Migration Execution (Day 2 - Planned Downtime)

#### 2.1 Put Old GeoNode in Maintenance Mode

```bash
# Option 1: Stop only Django (DB stays active)
docker-compose stop django

# Option 2: Read-only mode (if must stay online)
docker exec geonode_django python manage.py set_maintenance_mode on
```

#### 2.2 Final Sync and Export

```bash
# Last backup
./scripts/utils/backup_database.sh

# Export volume
./scripts/02_export_volumes.sh

# Verify export
tar -tzf geonode_uploaded.tar.gz | head -20
tar -tzf geonode_uploaded.tar.gz | wc -l  # Number of files
```

#### 2.3 Transfer

```bash
# Using provided script
./scripts/03_transfer_files.sh

# Or manually
scp -C geonode_uploaded.tar.gz user@new-server:/tmp/
```

#### 2.4 Import to New Server

```bash
# Stop Django container on new server
docker-compose stop django

# Import files
./scripts/04_import_to_new_server.sh

# Check permissions
docker run --rm -v geonode44_uploaded:/data alpine ls -la /data | head -20

# Fix permissions if needed
docker run --rm -v geonode44_uploaded:/data alpine chown -R 1000:1000 /data
```

### Phase 3: Database Migration

#### 3.1 Export Document Metadata from Old Server

```bash
# Export documents table
docker exec geonode32_db pg_dump -U postgres \
  -t documents_document \
  -t base_resourcebase \
  --data-only \
  geonode > documents_data.sql
```

#### 3.2 Import to New Server (if needed)

**Note:** Only if you're doing a fresh install. If keeping the same database, this step is not needed.

```bash
# Import to new database
docker exec -i geonode44_db psql -U postgres geonode < documents_data.sql
```

---

## Verification and Testing

### 4.1 Automated Verification

```bash
# Run verification script
./scripts/05_verify_migration.sh
```

The script checks:
- File count matches
- Total size matches
- Random file checksum verification
- Database records match files
- Permissions are correct

### 4.2 Manual Verification

```bash
# Check file count
docker exec geonode44_django find /usr/src/geonode/geonode/uploaded/documents -type f | wc -l

# Check total size
docker exec geonode44_django du -sh /usr/src/geonode/geonode/uploaded/documents

# Test random file access
docker exec geonode44_django ls -lh /usr/src/geonode/geonode/uploaded/documents/document/[SOME_ID]/

# Verify database count
docker exec geonode44_db psql -U postgres geonode -c "SELECT COUNT(*) FROM documents_document;"
```

### 4.3 UI Testing

```bash
# Start the new GeoNode
docker-compose up -d

# Test in browser:
# 1. Login to admin panel
# 2. Navigate to Documents
# 3. Try to download a few random PDFs
# 4. Check document details page
# 5. Verify thumbnails (if applicable)
```

### 4.4 Performance Testing

```bash
# Test file access speed
time docker exec geonode44_django cat /usr/src/geonode/geonode/uploaded/documents/document/123/example.pdf > /dev/null

# Check Django logs for any errors
docker-compose logs django | grep -i error

# Monitor resource usage
docker stats --no-stream
```

---

## Post-Migration

### 5.1 Update Document URLs (if domain changed)

```bash
# Update SITEURL in database if domain changed
docker exec geonode44_db psql -U postgres geonode -c "
  UPDATE base_resourcebase 
  SET thumbnail_url = REPLACE(thumbnail_url, 'old-domain.com', 'new-domain.com');
"
```

### 5.2 Reindex Search

```bash
# Rebuild search index
docker exec geonode44_django python manage.py rebuild_index --noinput
```

### 5.3 Clear Caches

```bash
# Clear Django cache
docker exec geonode44_django python manage.py clear_cache

# Restart services
docker-compose restart
```

### 5.4 Update DNS/Firewall

```bash
# Update DNS records to point to new server
# Update firewall rules
# Update load balancer configuration (if applicable)
```

---

## Rollback Plan

### 6.1 If Migration Fails During Transfer

```bash
# Simply restart - files not yet modified on new server
# Clean up partial transfers
rm -rf /tmp/geonode_new_upload/*
```

### 6.2 If Migration Fails After Import

```bash
# Run rollback script
./scripts/utils/rollback.sh

# Or manually:
# 1. Stop new GeoNode
docker-compose down

# 2. Remove imported files
docker volume rm geonode44_uploaded

# 3. Restore from backup
docker volume create geonode44_uploaded
docker run --rm \
  -v geonode44_uploaded:/data \
  -v /backup:/backup \
  alpine tar xzf /backup/geonode_pdfs_YYYYMMDD.tar.gz -C /data
```

### 6.3 If Issues Discovered After Going Live

```bash
# Switch DNS back to old server
# Investigate issues on new server
# Re-run verification scripts
# Fix issues and re-migrate if needed
```

---

## Appendix

### A. Common File Paths

| Component | GeoNode 3.2 | GeoNode 4.4.x |
|-----------|-------------|---------------|
| Uploaded files | `/usr/src/geonode/geonode/uploaded` | `/usr/src/geonode/geonode/uploaded` |
| Documents | `/usr/src/geonode/geonode/uploaded/documents` | `/usr/src/geonode/geonode/uploaded/documents` |
| Thumbs | `/usr/src/geonode/geonode/uploaded/thumbs` | `/usr/src/geonode/geonode/uploaded/thumbs` |

### B. Important Database Tables

- `documents_document` - Main documents table
- `base_resourcebase` - Base resource metadata
- `auth_user` - User accounts
- `guardian_userobjectpermission` - Permissions

### C. Troubleshooting Quick Reference

| Symptom | Likely Cause | Solution |
|---------|--------------|----------|
| "Permission denied" | Wrong ownership | Run `chown -R 1000:1000` |
| Files not showing in UI | Cache not cleared | Run `clear_cache` command |
| 404 on document download | Path mismatch | Check `MEDIA_ROOT` setting |
| Slow access | Volume not mounted | Check `docker-compose.yml` |

---

## Support

For issues or questions:
1. Check [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)
2. Open an issue on GitHub
3. Contact GeoNode community forum