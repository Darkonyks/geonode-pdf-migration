# Frequently Asked Questions (FAQ)

## General Questions

### Q: How long does the migration take?

**A:** Migration time depends on:
- Number of files (~8000 PDFs: 1-3 hours)
- File size (15-20GB: 1-4 hours transfer time)
- Network speed between servers
- Disk I/O performance

**Typical timeline:**
- Preparation: 15-30 minutes
- Export: 30-60 minutes
- Transfer: 1-4 hours (depending on network)
- Import: 30-60 minutes
- Verification: 15-30 minutes

**Total: 3-7 hours** for a complete migration with ~8000 PDFs.

### Q: Can I do the migration without downtime?

**A:** Partial downtime is recommended but minimal:
- **Read-only mode**: Users can view but not upload during migration (minimal impact)
- **Full downtime**: Safer, typically 1-2 hours
- **No downtime**: Possible but risky - files uploaded during migration may be lost

**Recommendation:** Plan a 2-hour maintenance window during low-usage hours.

### Q: What if something goes wrong?

**A:** Multiple safety nets:
1. **Backups** created automatically before import
2. **Rollback script** available (`./scripts/utils/rollback.sh`)
3. **Old server** remains untouched
4. Can switch DNS back to old server immediately

### Q: Do I need to migrate the database too?

**A:** It depends on your scenario:

- **Same database, new application server**: No database migration needed
- **Complete new infrastructure**: Yes, migrate database separately using `pg_dump`/`pg_restore`
- **Version upgrade only**: Database schema may need migrations

**These scripts focus on file migration only.** For database migration, see [Database Migration Guide](docs/DATABASE_MIGRATION.md).

### Q: Will document URLs change?

**A:** Depends on your setup:
- **Same domain**: URLs stay the same ✓
- **New domain**: URLs will change, update with SQL:
  ```sql
  UPDATE base_resourcebase 
  SET thumbnail_url = REPLACE(thumbnail_url, 'old-domain.com', 'new-domain.com');
  ```

### Q: Can I test the migration first?

**A:** Yes! Recommended approach:
1. Set up test/staging server
2. Copy small subset of data
3. Run migration scripts
4. Verify everything works
5. Then do production migration

---

## Technical Questions

### Q: Why use Docker volumes instead of direct file copy?

**A:** Docker volumes:
- Preserve permissions and metadata
- Isolated from host filesystem
- Consistent across environments
- Better performance
- Easier to manage and backup

### Q: What's the difference between rsync and scp?

| Feature | rsync | scp |
|---------|-------|-----|
| Can resume | ✓ Yes | ✗ No |
| Incremental | ✓ Yes | ✗ No |
| Compression | ✓ Yes | ✓ Yes |
| Speed | Faster | Slower |
| Use case | Large files, unreliable network | Small files, reliable network |

**Recommendation:** Use rsync for production migrations.

### Q: How much disk space do I need?

**Required space on each server:**

**Old server:**
- Export directory: 1x file size (~20GB)
- Temporary: 0.5x file size (~10GB)
- **Total: ~30GB**

**New server:**
- Import archive: 1x file size (~20GB)
- Volume: 1x file size (~20GB)
- Backup: 1x file size (~20GB)
- **Total: ~60GB**

### Q: What happens to file permissions?

**A:** Scripts automatically:
1. Preserve original permissions during export
2. Set correct ownership (1000:1000) on import
3. Verify permissions after import

If issues occur, run: `docker run --rm -v VOLUME:/data alpine chown -R 1000:1000 /data`

### Q: Can I migrate to a different operating system?

**A:** Yes! Since files are in Docker volumes:
- Ubuntu → Debian: ✓ Works
- CentOS → Ubuntu: ✓ Works
- Linux → Windows: ⚠️ Possible but complex (use WSL2)

Docker abstracts the OS differences.

### Q: What about file metadata (creation date, etc.)?

**A:** The scripts preserve:
- ✓ File modification times
- ✓ File permissions
- ✓ File ownership (within container)
- ✓ Directory structure
- ⚠️ Extended attributes (depends on filesystem)

Database metadata (title, description, etc.) preserved separately.

---

## Troubleshooting Questions

### Q: Transfer failed halfway. Do I start over?

**A:** No! If using rsync:
```bash
# Just re-run the script - rsync will resume
./scripts/03_transfer_files.sh
```

If using scp, consider switching to rsync or split method.

### Q: Files are in volume but GeoNode can't see them

**Common causes:**
1. **Wrong permissions**: Run `chown -R 1000:1000`
2. **Volume not mounted**: Check `docker-compose.yml`
3. **Wrong path**: Verify `MEDIA_ROOT` setting

**Debug:**
```bash
# Check what Django sees
docker exec CONTAINER python manage.py shell
>>> from django.conf import settings
>>> import os
>>> print(settings.MEDIA_ROOT)
>>> print(os.listdir(settings.MEDIA_ROOT))
```

### Q: Verification shows mismatched file counts

**This is often normal:**
- Some files may be thumbnails, not documents
- Database may have soft-deleted records
- Orphaned files from previous cleanups

**If difference > 5%:** Investigate further using verification report.

### Q: Can I pause the migration?

**A:** Yes, at certain points:

**Safe pause points:**
- ✓ After export (archive created)
- ✓ After transfer (before import)
- ⚠️ During import (not recommended)

**To pause:**
1. Note which script you're on
2. Do not stop mid-script
3. Can wait hours/days before next step

### Q: Migration completed but site is slow

**Common causes:**
1. **Django cache**: Clear with `python manage.py clear_cache`
2. **Need restart**: `docker-compose restart`
3. **Resources**: Check CPU/RAM usage
4. **Indexes**: Rebuild search index

**Fix:**
```bash
docker exec CONTAINER python manage.py clear_cache
docker exec CONTAINER python manage.py rebuild_index --noinput
docker-compose restart
```

---

## Process Questions

### Q: Do I need to notify users?

**A:** Recommended notification timeline:
- **1 week before**: Announce planned maintenance
- **1 day before**: Reminder email
- **During migration**: Status page or banner
- **After migration**: Confirmation and any changes

### Q: What should I tell users?

**Template message:**
```
GeoNode will be undergoing maintenance on [DATE] from [TIME] to [TIME].

During this time:
- Document viewing will be unavailable
- Uploads will be disabled
- All data will be preserved

Expected downtime: 2 hours
We appreciate your patience!
```

### Q: Should I do this during business hours?

**A:** Best practices:
- ✓ Weekend or evening (low usage)
- ✓ Have team available for issues
- ✗ Avoid Monday mornings
- ✗ Avoid end of month (if users have deadlines)

### Q: How do I know if migration was successful?

**Verification checklist:**
- ✓ Verification script passes all checks
- ✓ Can login to GeoNode
- ✓ Can view document list
- ✓ Can download random documents
- ✓ Thumbnails display correctly
- ✓ Search works
- ✓ No errors in logs

---

## Advanced Questions

### Q: Can I migrate to a newer Python/Django version?

**A:** File migration works regardless of Python/Django version, but:
- Database migrations may be needed
- Code compatibility should be verified
- Test thoroughly in staging first

**These scripts only handle file migration.**

### Q: How do I migrate custom document types?

**A:** Scripts handle all file types by default:
- PDFs
- Images
- ZIP files
- Custom formats

All files in the `uploaded/documents/` directory are migrated.

### Q: Can I migrate to cloud storage (S3, etc.)?

**A:** These scripts migrate to another Docker volume. For cloud:
1. Run this migration first (volume → volume)
2. Then use GeoNode's built-in tools to sync to S3
3. Or use third-party tools like `rclone`

**Alternative:** Modify export to upload directly to S3 (advanced).

### Q: What about GeoServer data?

**A:** These scripts focus on uploaded documents. For GeoServer:
- Layers/data stores: Separate migration needed
- Use GeoServer's built-in backup/restore
- Or migrate data directory separately

### Q: Can I run migration scripts from CI/CD?

**A:** Yes! Scripts are designed for automation:
```bash
# Non-interactive mode
export BATCH_MODE=yes
./scripts/01_prepare_old_server.sh
./scripts/02_export_volumes.sh
# etc.
```

Add to your deployment pipeline.

### Q: How do I migrate between different GeoNode installations (not just versions)?

**A:** These scripts work for:
- ✓ Different GeoNode versions (3.2 → 4.4.x)
- ✓ Different servers
- ✓ Different Docker setups
- ⚠️ Different GeoNode distributions (may need adjustments)

For heavily customized GeoNodes, review and test scripts first.

---

## Post-Migration Questions

### Q: Do I need to keep the old server running?

**A:** Recommended timeline:
- **Week 1**: Keep running as fallback
- **Week 2-4**: Monitor new server, keep old as backup
- **After 1 month**: Can decommission if no issues

### Q: What should I monitor after migration?

**Key metrics:**
- Error rates in logs
- Document download success rate
- Page load times
- User complaints
- Disk usage

**Tools:**
```bash
# Watch logs
docker logs -f CONTAINER

# Monitor resources
docker stats

# Check disk space
df -h
```

### Q: How do I clean up after successful migration?

**Safe to delete after 1 month:**
```bash
# On old server
rm -rf /tmp/geonode_export_*
rm -rf /tmp/geonode_backup_*

# On new server
rm -rf /tmp/geonode_backup_before_import_*
rm /tmp/*.tar.gz
```

**Keep indefinitely:**
- Final backup archives
- Migration reports
- Database dumps

---

## Support

**Still have questions?**

1. Check [TROUBLESHOOTING.md](TROUBLESHOOTING.md)
2. Review [MIGRATION_GUIDE.md](MIGRATION_GUIDE.md)
3. Open a [GitHub Issue](https://github.com/your-repo/issues)
4. Ask on [GeoNode Forum](https://geonode.discourse.group/)
5. Email: support@example.com