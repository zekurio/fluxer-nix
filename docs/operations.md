# Operate and upgrade Fluxer

## Check the instance

```sh
systemctl status system-fluxer.slice
systemctl --failed
journalctl -b -u fluxer-api -u fluxer-worker -u fluxer-gateway
curl -fsS https://chat.example.com/api/_health
curl -fsS https://chat.example.com/.well-known/fluxer | jq '{version, endpoints}'
```

`/_health` on the public host checks Caddy alone. `/api/_health` reaches
the API. Check the discovery document if the browser loads but clients
try the wrong gateway or media URL.

On the API host, `fluxer-operator` passes one JSON request to the
privileged local socket. This read checks the status and hides the
configuration. Don't share the full response or expose the socket.

```sh
printf '%s\n' '{"target":"operator","path":"/admin/instance/config"}' \
  | sudo fluxer-operator | jq '{api_version, status, relay_error}'
```

Look for status 200. Status 0 means the relay couldn't complete the
request. Check `/run/fluxer/operator.sock` and the API log.

## Back up and restore

Schedule downtime for a consistent backup. Stop secondary hosts first,
then the primary. On each host run the following and wait for the stop
jobs to finish.

```sh
sudo systemctl stop fluxer.target
systemctl list-jobs
systemctl status system-fluxer.slice
```

The target leaves PostgreSQL and Caddy running. By default it stops
the local NATS and Meilisearch instances too. Check for other users of
these services before stopping them. On the primary, dump the default
database into a private backup directory.

```sh
umask 077
sudo -u postgres pg_dump -Fc fluxer > fluxer.dump
pg_restore --list fluxer.dump > fluxer.contents
```

Save the system configuration and lock file with the dump. Include the
following data in the same backup. Preserve permissions, ownership and
hidden files. Resolve symlinks with `sudo readlink -f` and back up the
contents of the target directory too.

| Data | Default location |
| --- | --- |
| Generated secrets and records of generated keys | `/var/lib/fluxer-secrets` |
| SeaweedFS data and metadata | `/var/lib/fluxer-seaweedfs` (usually under `/var/lib/private`) |
| Filesystem storage, including `.layout` and `.meta` | `/var/lib/fluxer-objects` |
| Valkey append-only files | `/var/lib/redis-fluxer` |
| NATS JetStream | `/var/lib/nats` |
| Meilisearch | `/var/lib/meilisearch` |

For external services, take the corresponding database, bucket and queue
backups. Include any credentials and tunnel keys your secret manager
provides. Encrypt backups and test a restore on an isolated host.

Start the primary with `sudo systemctl start fluxer.target`, then start
the other hosts. To restore, keep the target stopped while you restore
the matching system version, secret files, service data and database.
Use a clean database owned by the Fluxer role and restore the dump with
`pg_restore`. Check the service versions before restoring raw data files.
Verify sign-in and open an old attachment before accepting new writes.

## Upgrade

1. Save your current system flake and lock file. Read the upstream
   release notes between the old and new [server pins](../pkgs/fluxer/release.json).
2. Run `nix flake update fluxer-nix` in your system flake. Review the
   lock diff and build each host with `sudo nixos-rebuild build --flake .#HOST`.
   Keep the same lock file on every machine.
3. Back up the instance. Switch the primary with
   `sudo nixos-rebuild switch --flake .#HOST`. If you stopped the target
   for the backup, start it. Watch `journalctl -fu fluxer-api` for migrations.
4. Switch and start the remaining hosts. Check discovery, send a message,
   open an existing upload and join a voice channel if enabled.

A NixOS rollback changes the binaries. Fluxer may already have migrated
the database. If the previous version can't read the new state, stop the
instance and restore the pre-upgrade backup before starting it again.
Switching storage backends or KV modes also requires a separate data
migration.

## Troubleshooting

| Symptom | First checks |
| --- | --- |
| Setup token missing | Read `/run/credentials/fluxer-api.service/FLUXER_SETUP_TOKEN` as root while the API runs. With generation off, supply the file in `secrets`. |
| Generator refuses to start | Read `journalctl -u fluxer-secrets`. Restore missing or empty files and both VAPID keys from backup. Deleting the hidden records can cause key replacement. |
| A changed file has no effect | systemd loads credentials at service start. After deploying matching files to every host, run `sudo systemctl restart fluxer.target` on each. |
| API startup stalls | Check `systemctl --failed`, the PostgreSQL log and `curl -fsS http://127.0.0.1:8222/healthz` on the NATS host. Check the internal services' health ports before restarting the API. |
| PostgreSQL statistics warning | On an external server, check the `pg_stat_statements` preload and extension and the role's access to `pg_read_all_settings`. |
| Chat connects but messages time out | Check `sudo fluxer-gateway-ctl ping`, gateway membership, NATS credentials and the API address on each host. Remote services may retry until the API starts. |
| Upload returns 403 | Check the bucket names, media proxy secrets and public origin on both sides. With filesystem storage check `journalctl -u fluxer-objects` and the object disk mount. |
| Voice connects without sound | Verify the advertised IP, NAT and TCP 7881 and UDP 7882 from outside the network. A working signalling WebSocket alone doesn't carry media. |
| Push subscription exists but nothing arrives | Check browser permission, the worker and push logs, the VAPID pair and outbound connectivity to the push provider. |
