# Troubleshooting Guide

Common issues and solutions for GeoNode PDF migration.

## Table of Contents

1. [Permission Issues](#permission-issues)
2. [Transfer Problems](#transfer-problems)
3. [Import Failures](#import-failures)
4. [Database Issues](#database-issues)
5. [Application Errors](#application-errors)
6. [Performance Issues](#performance-issues)

---

## Permission Issues

### Problem: "Permission denied" when accessing files

**Symptoms:**
```
Permission denied: '/usr/src/geonode/geonode/uploaded/documents/...'
```

**Causes:**
- Wrong file ownership in Docker volume
- Container running as wrong user
- Volume mounted with wrong permissions

**Solutions:**

1. **Fix ownership in volume:**
```bash
docker run --rm -v VOLUME_NAME:/data alpine chown -R 1000:1000 /data
```

2. **Check container user:**
```bash
docker exec CONTAINER_NAME id
# Should show uid=1000
```

3. **Fix if running as wrong user:**
```bash
# In docker-compose.yml, add:
services:
  django:
    user: "1000:1000"
```

4. **For bind mounts, fix host permissions:**
```bash
sudo chown -R 1000:1000 /path/to/uploaded
```

### Problem: Cannot write to volume

**Solution:**
```bash
# Check volume mount is read-write
docker inspect CONTAINER_NAME | grep -A5 "Mounts"

# Remount if needed
docker-compose down
# Edit docker-compose.yml, ensure no :ro flag
docker-compose up -d
```

---

## Transfer Problems

### Problem: rsync fails with "Connection refused"

**Causes:**
- SSH not running on target
- Firewall blocking SSH
- Wrong SSH port

**Solutions:**

1. **Test SSH connection:**
```bash
ssh -v user@server-ip
```

2. **Check firewall:**
```bash
# On target server
sudo ufw status
sudo ufw allow 22/tcp
```

3. **Use custom SSH port:**
```bash
rsync -avz -e "ssh -p 2222" source/ user@server:/destination/
```

### Problem: Transfer interrupted/incomplete

**Solution:**

1. **Resume rsync transfer:**
```bash
# Rsync automatically resumes
./scripts/03_transfer_files.sh
```

2. **For SCP, use split method:**
```bash
# Edit config:
TRANSFER_METHOD="split"
./scripts/03_transfer_files.sh
```

### Problem: "No space left on device"

**Solutions:**

1. **Check disk space:**
```bash
df -h /tmp
df -h /var/lib/docker
```

2. **Clean up Docker:**
```bash
docker system prune -a
docker volume prune
```

3. **Use different directory:**
```bash
# In config:
EXPORT_DIR="/mnt/large_disk/geonode_export"
```

---

## Import Failures

### Problem: Archive extraction fails

**Symptoms:**
```
tar: unexpected EOF
tar: Error is not recoverable
```

**Causes:**
- Corrupted archive
- Incomplete transfer
- Wrong format

**Solutions:**

1. **Verify archive integrity:**
```bash
tar -tzf archive.tar.gz > /dev/null
```

2. **Check checksum:**
```bash
md5sum archive.tar.gz
# Compare with .md5 file
```

3. **Re-transfer if corrupted:**
```bash
./scripts/03_transfer_files.sh
```

### Problem: Import succeeds but no files visible

**Causes:**
- Files extracted to wrong location
- Volume not mounted correctly

**Solutions:**

1. **Check where files went:**
```bash
docker run --rm -v VOLUME_NAME:/data alpine find /data -name "*.pdf" | head
```

2. **Verify volume mount in container:**
```bash
docker inspect CONTAINER_NAME --format '{{range .Mounts}}{{.Destination}} -> {{.Source}}{{"\n"}}{{end}}'
```

3. **Check upload path in Django:**
```bash
docker exec CONTAINER_NAME python manage.py shell
>>> from django.conf import settings
>>> print(settings.MEDIA_ROOT)
```

---

## Database Issues

### Problem: File count doesn't match database count

**Symptoms:**
- 8000 files on disk
- Only 7500 in database

**Diagnosis:**
```bash
# Count files
docker exec CONTAINER find /uploaded/documents -name "*.pdf" | wc -l

# Count DB records
docker exec DB_CONTAINER psql -U postgres geonode -c \
  "SELECT COUNT(*) FROM documents_document;"
```

**Solutions:**

1. **Find orphaned files:**
```bash
# List files not in database
./scripts/utils/find_orphaned_files.sh
```

2. **Import missing documents:**
```bash
docker exec CONTAINER python manage.py import_documents
```

3. **Clean up orphaned files (if intentional):**
```bash
# After verifying they're truly orphaned
docker exec CONTAINER python manage.py cleanup_orphaned_files
```

### Problem: Database connection errors

**Symptoms:**
```
django.db.utils.OperationalError: could not connect to server
```

**Solutions:**

1. **Check database container:**
```bash
docker ps | grep db
docker logs DB_CONTAINER
```

2. **Verify database connectivity:**
```bash
docker exec CONTAINER psql -h db -U postgres -c "SELECT 1;"
```

3. **Check DATABASE_URL:**
```bash
docker exec CONTAINER env | grep DATABASE
```

---

## Application Errors

### Problem: 404 errors when downloading documents

**Causes:**
- Wrong MEDIA_URL configuration
- Nginx not serving media files
- Files in wrong location

**Solutions:**

1. **Check MEDIA_URL in settings:**
```bash
docker exec CONTAINER python manage.py shell
>>> from django.conf import settings
>>> print(settings.MEDIA_URL)
>>> print(settings.MEDIA_ROOT)
```

2. **Verify Nginx configuration:**
```bash
docker exec nginx cat /etc/nginx/conf.d/default.conf | grep media
```

3. **Test direct file access:**
```bash
curl -I http://localhost/uploaded/documents/document/123/file.pdf
```

### Problem: Thumbnails not displaying

**Causes:**
- Thumbnails not migrated
- Thumbnail generation failed
- Wrong permissions on thumbs directory

**Solutions:**

1. **Check if thumbs directory exists:**
```bash
docker exec CONTAINER ls -la /uploaded/thumbs/
```

2. **Regenerate thumbnails:**
```bash
docker exec CONTAINER python manage.py migrate_thumbnails
```

3. **Fix permissions:**
```bash
docker run --rm -v VOLUME:/data alpine chown -R 1000:1000 /data/thumbs
```

### Problem: "Template does not exist" errors

**Cause:**
- Django static files not collected after migration

**Solution:**
```bash
docker exec CONTAINER python manage.py collectstatic --noinput
docker-compose restart
```

---

## Performance Issues

### Problem: Slow file access after migration

**Causes:**
- Volume on slow storage
- Too many files in single directory
- Insufficient resources

**Solutions:**

1. **Check I/O performance:**
```bash
docker run --rm -v VOLUME:/data alpine sh -c \
  "dd if=/dev/zero of=/data/testfile bs=1M count=100 && \
   dd if=/data/testfile of=/dev/null bs=1M"
```

2. **Increase Docker resources:**
```bash
# In docker-compose.yml:
services:
  django:
    mem_limit: 2g
    cpus: 2
```

3. **Use SSD storage for volumes:**
```bash
# Move volume to SSD mount point
# Stop container, copy data, update mount point
```

### Problem: High memory usage after migration

**Cause:**
- Django caching all file metadata

**Solutions:**

1. **Clear Django cache:**
```bash
docker exec CONTAINER python manage.py clear_cache
```

2. **Restart services:**
```bash
docker-compose restart
```

3. **Tune cache settings:**
```python
# In settings.py
CACHES = {
    'default': {
        'BACKEND': 'django.core.cache.backends.filebased.FileBasedCache',
        'LOCATION': '/var/tmp/django_cache',
        'OPTIONS': {
            'MAX_ENTRIES': 1000
        }
    }
}
```

---

## Emergency Procedures

### Rollback Migration

If critical issues occur:

```bash
# Run rollback script
./scripts/utils/rollback.sh

# Or manually:
docker-compose down
docker volume rm NEW_VOLUME
docker volume create NEW_VOLUME
docker run --rm \
  -v NEW_VOLUME:/data \
  -v /backup:/backup:ro \
  alpine tar xzf /backup/backup_file.tar.gz -C /data
docker-compose up -d
```

### Switch back to old server

1. Update DNS to point to old server
2. Verify old server is still running
3. Investigate issues on new server
4. Plan second migration attempt

---

## Getting Help

If issues persist:

1. **Collect logs:**
```bash
docker logs CONTAINER > django.log
docker logs DB_CONTAINER > db.log
```

2. **Run diagnostics:**
```bash
./scripts/05_verify_migration.sh > diagnostics.txt
```

3. **Check GeoNode forums:**
- [GeoNode Discourse](https://geonode.discourse.group/)

4. **Open GitHub issue:**
- Include logs, diagnostics, and configuration (sanitized)
- [GitHub Issues](https://github.com/your-repo/issues)

5. **Contact support:**
- Email: support@example.com
- Include migration report and error logs