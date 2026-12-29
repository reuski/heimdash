# heimdash

A self-hosted dashboard for Linux services and resources. One Zig binary serves the page, embedded assets and live [Datastar](https://data-star.dev/) updates. The NixOS module generates the JSON configuration.

## Commands

```sh
nix develop
zig build test
zig build
zig build run -- --config /path/to/config.json
git diff --check
nix flake check
nix build .#default
nix fmt
```

## Display

The sampler reads Linux counters every 15 seconds and keeps up to eight hours in memory. Metrics and uptime refresh every 30 seconds. Each trace spans the available history. The line shows the mean and the shaded area shows the range.

| Row     | Meter                                             | Trace                        | Reading                                    |
| ------- | ------------------------------------------------- | ---------------------------- | ------------------------------------------ |
| CPU     | Utilization                                       | Utilization                  | Usage and one-minute load                  |
| MEM     | Used memory                                       | Used memory                  | Available memory                           |
| THERM   | Fraction of critical temperature                  | Same scale                   | Hottest thermal zone                       |
| NET I/O | Receive and transmit rates relative to link speed | Receive rate                 | Download and upload per second             |
| PSI     | Highest pressure                                  | Highest pressure             | CPU, memory and I/O stall percentages      |
| Disks   | Used space                                        | Combined read and write rate | Free space and available drive temperature |

Network and disk activity traces scale to the observed peak. PSI shows the percentage of time tasks stalled waiting for CPU, memory or I/O, averaged over ten seconds. `WARN` and `CRIT` mark inclusive thresholds. The hostname takes the color of the most severe resource warning.

Open dashboards share service checks once per minute. HTTP success, redirects, 401 and 403 count as reachable. Probes and summaries each have a two-second timeout. A missing summary leaves the reachability result intact. The launch link always uses `url`.

The header shows the hostname, uptime and number of reachable services out of the total. A filled square means reachable, a hollow square means checking and a cross means down. `Updates stale` means no patch arrived for a minute. `Updates offline` indicates a disconnected stream. The last readings stay in place while the browser reconnects.

## Dependency updates

Run `nix flake update` to refresh the development and build tools from `nixos-unstable`. The daily `Update dependencies` workflow updates `flake.lock` and the embedded Datastar bundle together. Dependabot checks GitHub Actions weekly.

## Config

```json
{
  "listen": "127.0.0.1:8080",
  "mounts": ["/", "/srv/media"],
  "networkInterface": "enp1s0",
  "services": [
    {
      "name": "Jellyfin",
      "url": "http://jellyfin.example.invalid",
      "check": "http://jellyfin.example.invalid/System/Info/Public",
      "kind": "jellyfin",
      "credential": "jellyfin-api-key"
    },
    {
      "name": "Home Assistant",
      "url": "http://home-assistant.example.invalid",
      "kind": "home_assistant",
      "credential": "home-assistant-token",
      "entity": "sensor.outside_temperature"
    }
  ],
  "thresholds": {
    "cpu": { "warn": 75, "critical": 90 },
    "memory": { "warn": 80, "critical": 90 },
    "disk": { "warn": 80, "critical": 90 },
    "disks": [{ "mount": "/srv/media", "warn": 90, "critical": 97 }],
    "temperature": { "warn": 75, "critical": 85 }
  }
}
```

## Config Keys

| Key                           | Default             | Notes                     |
| ----------------------------- | ------------------- | ------------------------- |
| `listen`                      | required            | bind address              |
| `mounts`                      | required            | `statfs` usage rows       |
| `networkInterface`            | Linux default route | down/up throughput source |
| `services[].name`             | required            | display label             |
| `services[].url`              | required            | link target               |
| `services[].check`            | `url`               | reachability probe target |
| `services[].api`              | `url`               | summary request base      |
| `services[].kind`             | none                | summary adapter           |
| `services[].credential`       | none                | systemd credential name   |
| `services[].entity`           | none                | Home Assistant entity id  |
| `services[].stamp`            | none                | Unix-timestamp stamp file |
| `thresholds.cpu`              | `75/90`             | percent                   |
| `thresholds.memory`           | `80/90`             | percent                   |
| `thresholds.disk`             | `80/90`             | percent                   |
| `thresholds.disks[]`          | none                | per-mount disk percent    |
| `thresholds.temperature`      | `75/85`             | Celsius                   |
| `thresholds.disk_temperature` | `70/80`             | Celsius                   |
| `thresholds.pressure`         | `25/50`             | PSI `some avg10` percent  |

## Service Kinds

| Kind             | Credential                   | Summary                  |
| ---------------- | ---------------------------- | ------------------------ |
| `adguard`        | optional `username:password` | protection, DNS stats    |
| `jellyfin`       | API key                      | media count              |
| `sonarr`         | API key                      | queue count              |
| `radarr`         | API key                      | queue count              |
| `lidarr`         | API key                      | queue count              |
| `prowlarr`       | API key                      | indexers, health alerts  |
| `qbittorrent`    | API key                      | transfer rates           |
| `sabnzbd`        | API key                      | queue state and count    |
| `home_assistant` | token + `entity`             | entity state             |
| `audiobookshelf` | API token                    | book count, duration     |
| `vaultwarden`    | admin token                  | registered users         |
| `maintainerr`    | none                         | reclaimable storage      |
| `valheim`        | none                         | online state, players    |
| `calibre`        | `username:password`          | Calibre-Web book count   |
| `navidrome`      | `username:password`          | song count               |
| `skaldi`         | none                         | playback and queue       |
| `tome`           | none                         | reading, books this year |
| `trek`           | none                         | database readiness       |
| `mumble`         | none                         | connected users          |
| `attic`          | none                         | last-primed age (stamp)  |
| `backup`         | none                         | backup age (stamp)       |
| `ntfy`           | none                         | new notifications (24h)  |

For Mumble, set `api` to `udp://host:port`. A backup is down when its stamp is missing, invalid or older than 36 hours.

For Vaultwarden reachability alone, set `check` to the server's `/alive` URL and omit `kind` and `credential`. The optional user count requires an admin login on each refresh and can trigger rate limiting.

## Credentials

| Surface        | Value                                       |
| -------------- | ------------------------------------------- |
| Nix option     | `services.heimdash.credentials.<name>.path` |
| systemd        | `LoadCredential=<name>:<path>`              |
| JSON config    | `"credential": "<name>"`                    |
| runtime lookup | `$CREDENTIALS_DIRECTORY/<name>`             |

## NixOS

```nix
{
  inputs.heimdash.url = "github:reuski/heimdash";

  outputs = { nixpkgs, heimdash, ... }: {
    nixosConfigurations.server = nixpkgs.lib.nixosSystem {
      modules = [
        heimdash.nixosModules.default
        {
          services.heimdash = {
            enable = true;
            listen = "127.0.0.1:8080";
            mounts = [ "/" "/srv/media" ];
            networkInterface = "enp1s0";
            services = [
              {
                name = "Jellyfin";
                url = "http://jellyfin.example.invalid";
                kind = "jellyfin";
                credential = "jellyfin-api-key";
              }
            ];
            thresholds.temperature = {
              warn = 75;
              critical = 85;
            };
            credentials.jellyfin-api-key.path = "/run/secrets/jellyfin-api-key";
          };
        }
      ];
    };
  };
}
```

## Routes

| Method | Path           | Response                             |
| ------ | -------------- | ------------------------------------ |
| `GET`  | `/`            | HTML                                 |
| `GET`  | `/stream`      | `text/event-stream` Datastar patches |
| `GET`  | `/style.css`   | embedded CSS                         |
| `GET`  | `/datastar.js` | embedded JS                          |

All routes support `HEAD`. The HTML references content-versioned asset URLs. The page and event stream use `Cache-Control: no-store`.

## License

[AGPL-3.0-only](./LICENSE)
