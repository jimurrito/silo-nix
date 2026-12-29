# silo-nix

Nix flake for [Silo](https://github.com/Silo-Server/silo-server), the
self-hosted media server for films, series, audiobooks, ebooks, podcasts and
manga. Everything is built from source, including Silo's own FFmpeg.

> Silo is pre-release upstream. APIs, configuration and database migrations
> may change before 1.0; back up before updating.

## What's in here

| Output | What it is |
|---|---|
| `packages.<system>.silo-server` (default) | The server: Go backend (cgo + libvips 8.19) with the React web app embedded. Wrapped with silo-ffmpeg, `pg_dump`/`pg_restore` 18, tesseract (image-subtitle OCR), git + Node.js (Jellyfin Web installer) and Noto fonts (subtitle burn-in). |
| `packages.<system>.silo-node` | The cgo-free node build (`-tags silo_node`) for transcode and proxy nodes: no libvips, no web app, much smaller. |
| `packages.<system>.silo-ffmpeg` | [silo-ffmpeg](https://github.com/Silo-Server/silo-ffmpeg) 8.1.3-silo8: nixpkgs' jellyfin-ffmpeg with Silo's overlay (`silo_tonemap`, `silo_scale`, `silo_subtitles_*`, incl. CUDA and OpenCL variants) and codec patches, built against nv-codec-headers 13 like upstream. |
| `packages.<system>.silo-web` | The web app on its own (Vite build), an input of `silo-server`. |
| `nixosModules.default` | `services.silo`: server, api, transcode or proxy mode, with local PostgreSQL + pgvector, Redis and Meilisearch wired up. |
| `overlays.default` | Adds the packages above to `pkgs`. |
| `nixosConfigurations.test-vm` | Interactive QEMU VM running Silo with sample media, built on jimurrito/nixos-test-vm (see Quick try). |
| `checks.<system>.nixos-*` | NixOS VM tests: an integrated server, and a server + declared transcode node. |

Systems: `x86_64-linux`, `aarch64-linux`.

## Quick try

The fastest way to see Silo is the interactive test VM, built on
[jimurrito/nixos-test-vm](https://github.com/jimurrito/nixos-test-vm):

```sh
nix run github:jimurrito/silo-nix#nixosConfigurations.test-vm.config.system.build.vm
# or, with nixos-test-vm's CLI module installed:
nixos-test-vm github:jimurrito/silo-nix#test-vm
```

It boots headless into your terminal (quit with `qqq`, or `Ctrl+A X`) and
runs Silo with PostgreSQL, Redis and Meilisearch. Ports 8080, 8096 and 13378
are forwarded, so open <http://localhost:8080> on the host and complete
onboarding. Add a library pointing at `/srv/media/movies` or `/srv/media/tv`:
on first boot the VM generates a small sample library there (an SDR H.264
film, an HDR10 HEVC film to exercise tone mapping, and a two-episode series).
The VM's disk (`silo-test-vm.qcow2`) is created in the current directory;
delete it for a fresh start.

Just the binary:

```sh
nix build github:jimurrito/silo-nix
./result/bin/silo                         # needs DATABASE_URL and SECRET_KEY
```

## NixOS

```nix
{
  inputs.silo.url = "github:jimurrito/silo-nix";

  outputs = { nixpkgs, silo, ... }: {
    nixosConfigurations.media = nixpkgs.lib.nixosSystem {
      modules = [
        silo.nixosModules.default
        {
          services.silo = {
            enable = true;
            openFirewall = true;
            # Your media must be readable by the silo user.
            extraGroups = [ "media" ];
          };
        }
      ];
    };
  };
}
```

Then open `http://<host>:8080` and finish onboarding. That's everything: the
module creates a PostgreSQL database with `vector`, `citext` and `pg_trgm`, a
Redis on a Unix socket, generates `SECRET_KEY` and runs Silo hardened under
systemd.

> **Back up `/var/lib/silo/secret-key`.** It encrypts the credentials Silo
> stores in the database; a database backup is unreadable without it. Supply
> your own with `services.silo.secretKeyFile` (sops-nix, agenix, ...) to
> manage it like your other secrets.

### Common options

```nix
services.silo = {
  enable = true;
  openFirewall = true;          # 8080, 8096 (Jellyfin API), 13378 (ABS API), UDP 8094, mDNS
  secretKeyFile = "/run/secrets/silo-secret-key";
  environmentFile = "/run/secrets/silo.env";   # e.g. SILO_TMDB_API_KEY=...

  # Any Silo env var. Setting one here locks it in the admin UI.
  settings = {
    SILO_SERVER_NAME = "Living room";
    SILO_PUBLIC_URL = "https://silo.example.com";
    SILO_TRUSTED_PROXIES = [ "127.0.0.1/32" "::1/128" ];
  };

  # Search with Meilisearch instead of PostgreSQL full-text.
  meilisearch = {
    enable = true;
    masterKeyFile = "/run/secrets/meili-master-key";
  };

  # VA-API / QSV / NVENC. Also configure hardware.graphics for your GPU.
  hardwareAcceleration.enable = true;

  # Transcode scratch; tmpfs-backed if you have the RAM.
  transcodeDir = "/var/cache/silo/transcode";

  # Media is read-only under ProtectSystem=strict unless listed here.
  readWritePaths = [ "/srv/media" ];
};
```

Hardware transcoding on Intel, for example:

```nix
hardware.graphics = {
  enable = true;
  extraPackages = with pkgs; [ intel-media-driver vpl-gpu-rt intel-compute-runtime ];
};
services.silo.hardwareAcceleration.enable = true;
```

### External PostgreSQL / Redis

```nix
services.silo = {
  database.createLocally = false;
  database.urlFile = "/run/secrets/silo-database-url";  # postgres://silo:pw@db:5432/silo
  redis.createLocally = false;
  redis.urlFile = "/run/secrets/silo-redis-url";        # optional
};
```

The database needs the `vector`, `citext` and `pg_trgm` extensions (create
`vector` as a superuser; it is not a trusted extension).

### Transcode nodes, declaratively

Generate a key per node; the number is the node's id:

```sh
nix run .#silo-server -- node-key generate --id 1 > gpu-1.key
```

On the main server:

```nix
services.silo.transcodeNodes.gpu-1 = {
  url = "http://gpu-1.lan:8090";
  keyFile = "/run/secrets/silo-gpu-1-node-key";
};
```

On the node (it uses the slim `silo-node` package, and needs no database,
Redis or secret key):

```nix
services.silo = {
  enable = true;
  mode = "transcode";
  openFirewall = true;
  hardwareAcceleration.enable = true;
  node = {
    coreUrl = "http://silo.lan:8080";
    keyFile = "/run/secrets/silo-gpu-1-node-key";
    publicUrl = "http://gpu-1.lan:8090";
  };
};
```

Mount media at the same paths as on the main server. `mode = "proxy"` works
the same way, with the key issued in the admin UI.

## Packaging notes

- **Go 1.27.5 / libvips 8.19** come from nixos-unstable, which is why this
  flake follows it.
- **Typecheck skipped:** the web build runs `vite build` directly. Upstream's
  `pnpm run build` typechecks first with `tsrs`, a prebuilt native binary that
  can't run in the sandbox; it only checks types.
- **FFmpeg discovery:** Silo looks for `/opt/silo-ffmpeg/bin/ffmpeg` first;
  that path is patched to silo-ffmpeg in the store. Override with
  `silo-server.override { ffmpeg = pkgs.jellyfin-ffmpeg; }` to save the
  build, at the cost of the `silo_*` filters (Silo falls back).
- **Go tests** are off (`doCheck = false`): most packages need PostgreSQL,
  Redis and FFmpeg fixtures. The VM tests cover the built artifacts instead.
- **Not packaged:** the darwin transcode node as a signed app, the omnibus
  s6 container (NixOS replaces it), and the Intel legacy Media SDK runtime
  (add `intel-media-sdk` to `hardware.graphics.extraPackages` for Gen8–11).

## Updating

```sh
nix develop -c ./update.sh            # latest release
nix develop -c ./update.sh v0.25.0    # a specific tag
nix flake check -L
```

The script bumps the source pin and refreshes the pnpm and Go module hashes,
and warns when upstream moves to a new silo-ffmpeg.

### Automatically

[`.forgejo/workflows/update-silo.yml`](.forgejo/workflows/update-silo.yml)
does this weekly (Mondays 07:30 UTC) on the Forgejo `nixos` runner (or by hand from the Actions
tab). When Silo publishes a new release it:

1. runs `./update.sh`, and if the release needs a newer toolchain than the
   pinned nixpkgs, updates the `nixpkgs` input and tries again;
2. builds every package and the test VM;
3. runs `nix flake check`, including the NixOS VM tests when the runner has
   KVM;
4. commits `silo: <old> -> <new>` to `main` only if all of that passes. The
   push mirror then carries it to GitHub.

A failed run leaves `main` untouched. A new silo-ffmpeg upstream shows up as a
warning on the run; bump `pkgs/silo-ffmpeg.nix` by hand. If the automatic
token may not push to `main`, add a Forgejo token with write access as the
`RELEASE_TOKEN` secret.

## License

The Nix expressions, module, tests and scripts in this repository are licensed
under the GNU General Public License v3.0; see [LICENSE](LICENSE).

The software they package has its own licenses: Silo is AGPL-3.0-or-later
(with a platform library exception), and silo-ffmpeg binaries are
GPL-3.0-or-later.
