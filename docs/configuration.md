# Configure the services

All options below live under `services.fluxer`. Set `enable = true;`
for a whole instance. It turns on the components in the table, the
backing services, LiveKit, Caddy and secret generation. The firewall
stays closed unless you opt in. Set individual components to false to
remove them, or leave the top-level switch off and enable only the
components this host runs.

| Option | systemd unit | Default TCP port |
| --- | --- | --- |
| `api` | `fluxer-api` | 8080 |
| `worker` | `fluxer-worker` | No listener by default |
| `gateway` | `fluxer-gateway` | 8081, status 8082, Erlang 9100 |
| `mediaProxy` | `fluxer-media-proxy` | 8083 |
| `admin` | `fluxer-admin` | 8084 |
| `appProxy` | `fluxer-app-proxy` | 8085 |
| `gifs` | `fluxer-gifs` | 8091 |
| `messages` | `fluxer-messages` | 8092 |
| `snowflakes` | `fluxer-snowflakes` | 8093 |
| `unfurl` | `fluxer-unfurl` | 8094 |
| `users` | `fluxer-users` | 8095 |
| `push` | `fluxer-push` | 8126 |

Each component has `enable`, `package`, `settings` and `secrets`. Use
`port` for listeners. Gifs, messages, snowflakes, unfurl and users run a
router and shard together and serve requests over NATS. Their HTTP ports
report health. Exactly one worker should run cron. Set
`worker.enableCron = false;` on additional workers.

`listenAddress` defaults to `127.0.0.1`. Local URLs follow that address
and the selected ports. Wildcard binds use loopback for local requests.
On a [split instance](hosts.md), set the public `domain` on each host and
use `endpoints` for private routes.

## Settings and credentials

Use upstream environment variable names for settings. Strings, integers
and booleans work. Per-service settings take precedence over shared
settings. Use the typed options for addresses and ports so the listeners,
health checks and clients agree.

```nix
services.fluxer = {
  settings.FLUXER_EMAIL_FROM_EMAIL = "noreply@example.com";
  worker.settings.FLUXER_POSTGRES_MAX_CONNECTIONS = 12;
  secrets.FLUXER_EMAIL_SMTP_PASSWORD = config.sops.secrets.smtp.path;
  gateway.statusPort = 0;
};
```

A secret is an absolute path **string** outside the store. A Nix path
literal such as `./key` can copy the file to the store. Keep plaintext out
of `settings`, URLs and the flake. Root-only files from agenix, sops-nix
or another provisioner work. The module uses systemd credentials and
`FLUXER_<NAME>_FILE`. A secret replaces the setting of the same name.

`generateSecrets` fills in missing files under `/var/lib/fluxer-secrets`.
It records which keys it generated in hidden files. Back up the entire
directory. The generator stops if a recorded file disappears, a secret
is empty or the generated VAPID pair is incomplete. When supplying your
own Web Push keys, set both `FLUXER_VAPID_PRIVATE_KEY` and
`FLUXER_VAPID_PUBLIC_KEY`.

The [service definitions](../modules/services.nix) list which shared keys
each component receives. The app proxy receives none by default. The API
and worker receive most of the keys because their common loader checks
them at startup. They also receive unrecognized shared keys. Put a secret
in a component's own `secrets` to send it only there. For example, put
an admin SSO secret under `admin.secrets.FLUXER_ADMIN_SSO_CLIENT_SECRET`.

## Backing services

| Local switch | Server | To use another server |
| --- | --- | --- |
| `postgres.createLocally` | PostgreSQL, 5432 | Set `postgres.host`, `port`, `user`, `database` and supply `FLUXER_POSTGRES_PASSWORD` or a complete `FLUXER_POSTGRES_URL` file. |
| `valkey.createLocally` | Valkey, 6379 | Set `valkey.url` and `valkey.passwordFile`, or supply a complete `FLUXER_KV_URL` file. |
| `nats.createLocally` | NATS with JetStream, 4222 | Set `nats.url` and supply `FLUXER_NATS_AUTH_TOKEN`. |
| `search.createLocally` | Meilisearch, 7700 | Set `search.url` and supply `FLUXER_SEARCH_API_KEY`. |
| `s3.seaweedfs.enable` | SeaweedFS S3, 8333 | Set `s3.endpoint`, `region`, `accessKeyId` and supply `FLUXER_S3_SECRET_ACCESS_KEY`. |

Turn off the matching local switch first. Set `kvMode = "cluster";` with
a remote Redis cluster. The local Valkey password defaults to a generated
file. Fluxer reads it inside a URL assembled at boot. With external files
and local Valkey, supply `valkey.passwordFile` separately.

The module creates the `fluxer` user and group. Supply existing accounts
for other names. Local PostgreSQL uses peer authentication over its
socket. Its database, role and service user must have the same name.
`postgres.statementStats` defaults to true locally and preloads
`pg_stat_statements` for the whole PostgreSQL server. The first change
can restart PostgreSQL. Account for other databases on that host.

## Web and media

Caddy serves static files from `edge.staticPackage`. The app proxy serves
`appProxy.webPackage` and gets its discovery data from `endpoints.api`.
The API advertises `publicOrigin`, normally `https://` plus `domain`.
A custom origin changes the URLs clients see. Configure the external
listener separately.

For a directly exposed edge, set `edge.trustedProxies = [ ];` if no
upstream proxy supplies client addresses. The compatibility default
trusts private ranges. Behind another proxy, limit this setting to that
proxy's addresses. The setting affects all Caddy sites. To replace Caddy,
disable `edge.enable` and copy the route order and header handling from
[edge.nix](../modules/edge.nix). Keep internal routes private. Forward
WebSocket upgrades on `/gateway` and `/livekit/*`, and allow PUT requests
under `/media/*`. Set `livekit.url` explicitly when replacing the edge.

With S3, the default buckets are `fluxer`, `fluxer-uploads`,
`fluxer-reports` and `fluxer-harvests`. Create them yourself on external
storage or change `s3.buckets`. Path-style addressing is on by default.
Leave `s3.publicEndpoint` unset for uploads through the media proxy. For
direct browser access use a DNS name so the app proxy can derive
bucket origins. Configure expiry of unfinished uploads on the store.
Local SeaweedFS uses `s3.seaweedfs.uploadsTtl`, one day by default.

Filesystem storage uses the same bucket names as directories. Keep the
API, worker and media proxy on one host. Mount any separate object disk
at `/var/lib/fluxer-objects` before first start. The initializer writes
layout version 1 only in an empty directory. It refuses incompatible
layouts. The three writers need to create setgid directories, so only
these units relax `RestrictSUIDSGID` in this mode. The service user
owns the object directory. `storage.uploadsTtl` defaults to `"1d"`.
