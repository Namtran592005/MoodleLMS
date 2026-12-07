# Known Limitations

**English** | [Tiếng Việt](LIMITATIONS.vi.md)

An honest list of what this deployment does not do. Severity reflects the impact
when the problem happens in production, not how likely it is. Two of the three
highest risks were fixed on 2026-11-13: Redis now has a data volume and
`moodledata` is backed up with restic. Database dumps joined the same repository
on 2026-11-19. The remaining one, copies outside the server, is still open.

## The three highest risks

| # | Risk | Why it matters |
|---|---|---|
| 1 | `moodledata` backup — fixed 2026-11-13 | Was: user files, submissions and uploads existed only on this disk |
| 2 | Redis data volume — fixed 2026-11-13 | Was: recreating the container logged every user out |
| 3 | Backups only on the server disk | Disk failure loses every copy; only 7 daily and 4 weekly copies are kept |

## Architecture

| Limitation | Impact | Severity |
|---|---|---|
| Single host | Any reboot, Windows update or WSL restart takes the site down | High |
| Runs in WSL on a desktop | No UPS, static IP, remote access or hardware monitoring | High |
| `moodledata/` is a local bind mount | The `moodle` container cannot be replicated across machines | High |
| No load balancer | No failover, no rolling restarts | Medium |
| Shared CPU and RAM | A long import or backup slows every request | Medium |
| `restart: always` only | Recovers crashed processes, not a dead host | Medium |

## Data and recovery

| Limitation | Impact | Severity |
|---|---|---|
| Database dump once a day | Up to 24 hours of data lost; RPO about 24 h | High |
| File backup and database dump run together | A file uploaded during the backup window is orphaned on restore, not lost | Low |
| Backup stored on the same disk | Disk failure or ransomware loses every copy | High |
| No binlog | No point-in-time recovery; only the last dump | High |
| Restore never rehearsed | Real RTO unknown; likely 30 to 60 minutes | Medium |
| No MariaDB replica | No second copy to read from or promote | Medium |

## Performance

| Limitation | Impact | Severity |
|---|---|---|
| 4 GB RAM ceiling | Comfortable to about 100 concurrent users, then swap | Medium |
| 24 PHP-FPM children | More concurrency needs more memory, not more threads | Medium |
| MariaDB buffer pool 128 MB by default | Disk reads until tuned to 2 GB or more | Medium |
| `opcache.validate_timestamps=0` | Edited PHP files are ignored until the container restarts | Medium |
| `max_execution_time=300` vs `request_terminate_timeout 900` | Web tasks can die at 300 s even though PHP-FPM allows 900 s | Low |
| No CDN or object storage | All traffic and files hit one disk and one CPU | Medium |
| Only `gzip` compression | No brotli or zstd for proxied HTML, so text stays larger than the best available | Low |
| HTTP/1.1 only on port 80 | No multiplexing; a first visit is limited to six parallel connections per host | Low |
| No external search engine | Global search uses the database and slows with size | Low |
| 200 MB upload, 1 GB PHP memory | Two large concurrent uploads can exhaust memory | Low |
| Full InnoDB durability (`--innodb-flush-log-at-trx-commit=1`, `--sync-binlog=1`) | Every commit waits for `fsync`, so write-heavy imports and language pack checkouts are slower | Low |

## Security

| Limitation | Impact | Severity |
|---|---|---|
| The `cron` container runs commands as root with the same data mounts as `moodle_web` | A compromised scheduler controls the site and, through the database credentials, its data, but cannot create containers or reach the host | High |
| Secrets in plain `.env` | No rotation, no secrets manager, readable by the deploy account | Medium |
| No fail2ban or WAF | Only login endpoints are rate-limited; scanning and abuse are not blocked | Medium |
| Mutable minor image tags (`mariadb:12.3`, `redis:8.12`) | Patch releases still arrive without notice; builds are not digest-pinned | Low |
| No image scanning or signing | Vulnerable base images go unnoticed | Medium |
| No enforced 2FA or SSO | Password-only accounts, no central identity | Medium |
| CSP still needs `'unsafe-inline'` and `'unsafe-eval'` | Moodle prints inline scripts and TinyMCE calls `new Function`, so injected inline script is not blocked | Medium |
| CSP allows only YouTube | Vimeo, Google Drive and external images in course content are blocked by design | Low |
| No antivirus on uploads | Malicious files are stored and served | Low |
| Logs only on local disk | An attacker who gets in can erase the evidence | Low |

No container mounts `/var/run/docker.sock`. Supercronic runs each job locally in
the `cron` container (Fix 4), so the scheduler never needs the Docker API and
cannot create, start or delete containers, or inspect the environment of other
containers.

## Operations

| Limitation | Impact | Severity |
|---|---|---|
| Manual upgrades | Downtime and human error on every release | High |
| PHP stays on 8.5 | 8.6 fails twice: phpredis 6.3.0 does not compile (only unreleased master supports it) and Moodle's locked Composer packages require `~8.5.0`, so the boot-time install restart-loops the container | Low |
| `MOODLE_WWWROOT` must match the public URL | A wrong value breaks links, redirects and cookies; startup only warns | Medium |
| `docs/` is gitignored | Operational knowledge lives on one machine | Medium |
| No monitoring or alerting | Failures are found by users, not by the team | High |
| Single cron scheduler | If the `cron` container stops, no task runs and nothing reports it | Medium |
| No SMTP configured | Password resets and notifications do not send | Medium |

## Scaling

The design grows vertically only. Reaching about 1000 concurrent users requires
structural changes, not tuning:

1. Move MariaDB to its own server.
2. Move `moodledata` to S3 or shared NFS.
3. Move Redis out, or run a cluster.
4. Replicate `moodle` behind a load balancer with shared sessions.
5. Split cron and backup from the web container.

## What is acceptable

For a lab, a demo or a small deployment under about 100 users, most of these are
reasonable trade-offs for a stack that starts with one command. The items worth
fixing even at small scale are the ones marked High above, starting with the one
remaining backup risk. Everything else can wait until the deployment grows or the
data becomes valuable.

## Fix 1: back up files and the database with restic (applied)

**Status.** Applied on 2026-11-19, replacing the separate SQL dumps. One job now
writes two snapshots: a database dump tagged `db` and `moodledata` tagged
`files`. The first combined run held 5,673 files (72.1 MiB restored), added
25.9 MiB and stored 5.0 MiB; `restic ls latest --tag db /backup/dbdump` shows
the 22 MB dump. A staging restore produced the same 4,654 `filedir` files, and
importing the dump into a scratch database created all 499 tables with the same
`mdl_config.version`.

**Before.** `scripts/db-backup.sh` wrote plain SQL files (`moodle_<time>.sql`
and `moodle_latest.sql`) while `scripts/restic-job.sh` backed up only
`moodledata`. Two schedules, two retention policies, and an unencrypted copy of
the database on disk.

**Change.**

```text
php/Dockerfile            apt install restic mariadb-client
docker-compose.yml        drop the db mounts for /backup and /scripts
scripts/restic-job.sh     dump the DB, back up dump and moodledata separately
scripts/restic-restore.sh --db / --files / both, staging or --in-place
scripts/restic-clean.sh   delete snapshots for host moodle
cron/crontab              one restic job instead of two
```

The job runs `nice -n 19 sh /scripts/restic-job.sh` in the `cron` container at 02:00.
It writes `/backup/dbdump/moodle.sql` with `--single-transaction`, checks the
file is non-empty and contains `CREATE TABLE`, backs it up as the snapshot
tagged `db`, backs up `moodledata` as the snapshot tagged `files`, then removes
the plain SQL file. Excludes are unchanged: `cache`, `localcache`, `temp`,
`sessions`, `muc`, `environment`, `antivirus_quarantine` and `trashdir`.

Retention is seven daily and four weekly snapshots per tag: `--tag db` and
`--tag files`, each with `--keep-daily 7 --keep-weekly 4`, followed by one
`restic prune`. Two snapshots instead of one is what allows per-tag retention: a
combined snapshot can only be kept or dropped whole.

Because `filedir` names files by content hash and restic deduplicates and
compresses every chunk, unchanged files are never stored twice. A 22 MB dump
that changed little added 8.7 MB of input but only 1.0 MB stored, so keeping a
week of dumps costs little beyond the current copy.

**Verify.**

```bash
docker exec moodle_web restic snapshots
docker exec moodle_web restic ls latest --tag db /backup/dbdump
docker exec moodle_web restic check --read-data-subset=5%
```

**Restore.** `--db`, `--files`, or both; without `--in-place` the script only
writes to `backup/restore_<time>`:

```bash
bash scripts/restic-restore.sh --db
bash scripts/restic-restore.sh --files
bash scripts/restic-restore.sh --in-place
```

**Trade-offs.** The two snapshots are seconds apart, so a file deleted in that
window can be missing from the file snapshot while the database still refers to
it. The repository still sits on the same disk, so it protects against mistakes
and software faults, not against losing the disk. One database copy and one file
copy are kept; copies outside the server are Fix 3.
`RESTIC_PASSWORD` protects everything, including the database, so keep a copy
outside the server.

## Fix 2: give Redis a data volume (applied)

**Status.** Applied on 2026-11-13. `moodle_redis_data` is mounted at `/data`; a test key
survived `docker compose up -d --force-recreate redis`, and the site returned
200. The text below records what was done.

**Before.** AOF was enabled (`appendonly yes`) but `/data` was not mounted. The
AOF file sat in the container layer, so `docker compose down` followed by `up`,
or any rebuild, discarded it. Users were logged out and caches went cold.

**Change.** In `docker-compose.yml`:

```yaml
services:
  redis:
    volumes:
      - ./logs/redis:/var/log/redis
      - moodle_redis_data:/data

volumes:
  moodle_redis_data:
```

Applied by recreating the service once:

```bash
docker compose up -d redis
```

**Verify.** Write a key, recreate the container, read it back:

```bash
docker exec moodle_redis sh -c 'REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli set volume_check ok'
docker compose up -d --force-recreate redis
docker exec moodle_redis sh -c 'REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli get volume_check'
```

The second command must print `ok`. A plain restart is not enough as a test, because
it keeps the same container and would pass even without a volume.

**Trade-offs.** The volume is deleted by `docker compose down -v`, which is
correct: sessions and cache are disposable. It does not remove the need for a
database session fallback. Alternative: switch Moodle sessions to the database
handler, which survives Redis entirely but loses some speed.

## Fix 3: prune and copy backups off the server

**Status.** Pruning was applied on 2026-11-14 and made per tag on 2026-11-19;
retention later became seven daily plus four weekly snapshots per tag. The daily
job runs `restic forget` with `--tag db` and `--tag files`, each with
`--keep-daily 7 --keep-weekly 4`, then prunes. Copies outside the server are
still missing, so this section stays open.

**Before.** Snapshots accumulated forever, so `backup/` grew without bound.

**Remaining change.** Copy the restic repository to remote storage, for
example with rclone:

```bash
rclone sync backup/restic remote:moodle/restic
```

Two details matter more than the exact command:

- Copy only after the local run succeeded, otherwise the remote copy is older
  than what you think it is.
- Keep the rclone credentials in a `600` file, outside the repository.

**Verify.** Confirm the newest snapshots are recent, the database one contains
the dump, and the copy is readable:

```bash
docker exec moodle_web restic snapshots --latest 2 --tag db
docker exec moodle_web restic snapshots --latest 2 --tag files
docker exec moodle_web restic ls latest --tag db /backup/dbdump
rclone lsl remote:moodle/restic | tail -3
```

**Trade-offs.** Remote storage costs money and rclone credentials sit on the
host (keep them in a `600` file). Restoring from remote requires downloading
first, which adds time to the RTO. Do a restore drill after the first month.

## Fix 4: run cron without the Docker API (applied)

**Status.** Applied on 2026-12-03. Supercronic replaced Ofelia and the CetusGuard
proxy. No container mounts `/var/run/docker.sock`. Measured on the running stack:
five containers, `cron` healthy, the Moodle cron completes every minute,
`supercronic -test` reports the crontab valid, and no container has a socket
mount.

**Before.** Two steps led here. `cron` originally mounted
`/var/run/docker.sock:ro`; `:ro` only prevents writes to the socket file, so a
compromised scheduler could create a privileged container and take the host.
CetusGuard (2026-11-16) moved the socket into a proxy with an exec-only
allowlist, which removed container creation but still let the scheduler run root
commands in `moodle_web`. The scheduler itself was the remaining risk.

**Change.** Five files:

```text
php/Dockerfile        install Supercronic v0.2.52, SHA1-pinned
cron/crontab          the three jobs
docker-compose.yml    cron reuses moodle-web:5.3; remove Ofelia, socket-proxy,
                      socket_net; cron joins moodle_net
ofelia/               deleted
cetusguard/           deleted
```

`cron` is read-only, drops all capabilities and adds back only what the jobs
need (`SETUID`, `SETGID`, `CHOWN`, `FOWNER`, `DAC_OVERRIDE`). Supercronic runs
each command inside the container; `setpriv` drops the Moodle cron to
`www-data`. Because the jobs no longer cross a container boundary, there is no
socket, no proxy and no allowlist to keep in sync.

**Verify.**

```bash
docker compose ps
docker exec moodle_cron supercronic -test /etc/moodle-crontab
docker logs moodle_cron 2>&1 | grep -E 'job succeeded|job failed'
docker inspect $(docker ps -q) --format '{{.Name}} {{range .Mounts}}{{.Source}} {{end}}' | grep docker.sock
```

Five containers must be `Up` and `(healthy)`, the crontab must be valid, and the
`grep` for `docker.sock` must print nothing.

**Remaining risk.** A compromised `cron` container runs root commands with the
same data mounts as `moodle_web`: it can read `config.php`, the database password
and `RESTIC_PASSWORD`, alter the site or the database, and delete local backups.
It cannot create, start, stop or delete containers, read images, volumes or
networks, or reach the host filesystem. Removing this last risk means removing
scheduled jobs, not tightening the container.

**Trade-offs.** The cron container now holds the same mounts and secrets as the
web container, so a compromise there is as serious as a compromise of
`moodle_web`. Supercronic also waits for a running job instead of overlapping, so
a Moodle cron that takes longer than a minute runs late rather than in parallel;
that is the safer behaviour for this workload.
