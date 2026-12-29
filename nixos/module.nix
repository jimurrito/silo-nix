{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkOption
    mkIf
    mkMerge
    types
    literalExpression
    ;

  cfg = config.services.silo;

  siloPkgs = self.packages.${pkgs.stdenv.hostPlatform.system};

  isServer = lib.elem cfg.mode [
    "integrated"
    "api"
  ];
  isNode = !isServer;

  dataDir = "/var/lib/silo";

  # Silo's own SECRET_KEY lives here when the module generates it.
  generatedSecretKey = "${dataDir}/secret-key";

  dbURL =
    "postgres://${cfg.database.user}@/${cfg.database.name}"
    + "?host=${cfg.database.socketDir}&sslmode=disable";

  redisServer = config.services.redis.servers.silo;

  extensions = [
    "vector"
    "citext"
    "pg_trgm"
  ]
  ++ lib.optional cfg.database.enableQueryStats "pg_stat_statements";

  # Silo's migrations CREATE EXTENSION themselves, but `vector` is not a
  # trusted extension, so a non-superuser owner cannot. Create them up front
  # as the postgres superuser, as the NixOS immich module does.
  setupSQL = pkgs.writeText "silo-postgres-setup.sql" ''
    ${lib.concatMapStringsSep "\n" (e: ''CREATE EXTENSION IF NOT EXISTS "${e}";'') extensions}
    ${lib.concatMapStringsSep "\n" (e: ''ALTER EXTENSION "${e}" UPDATE;'') extensions}
    ALTER SCHEMA public OWNER TO "${cfg.database.user}";
  '';

  # Declared transcode nodes. Keys stay references: each is loaded as a
  # systemd credential and named by its path in the credentials directory.
  credentialsDir = "/run/credentials/silo.service";
  nodeCredential = name: "transcode-node-${name}";
  transcodeNodesFile = (pkgs.formats.json { }).generate "silo-transcode-nodes.json" {
    apiVersion = 1;
    nodes = lib.mapAttrs (name: node: {
      inherit (node) url;
      key.fromFile = "${credentialsDir}/${nodeCredential name}";
    }) cfg.transcodeNodes;
  };

  toEnvValue =
    v:
    if lib.isBool v then
      lib.boolToString v
    else if lib.isList v then
      lib.concatMapStringsSep "," toString v
    else
      toString v;
in
{
  options.services.silo = {
    enable = mkEnableOption "Silo, a self-hosted media server";

    package = mkOption {
      type = types.package;
      default = if isNode then siloPkgs.silo-node else siloPkgs.silo-server;
      defaultText = literalExpression ''
        if mode is "transcode" or "proxy" then silo-node else silo-server
      '';
      description = ''
        The Silo package. Transcode and proxy nodes default to the
        cgo-free `silo-node` build, which leaves out libvips and the web app.
      '';
    };

    mode = mkOption {
      type = types.enum [
        "integrated"
        "api"
        "transcode"
        "proxy"
      ];
      default = "integrated";
      description = ''
        What this server runs (`MODE`).

        - `integrated`: everything in one process, the usual single-server setup.
        - `api`: an API server sharing PostgreSQL and Redis with other API servers.
        - `transcode`: a transcode node. It holds no database, Redis or
          secret: it takes everything from the main server at
          {option}`services.silo.node.coreUrl` with the key in
          {option}`services.silo.node.keyFile`.
        - `proxy`: a proxy node, configured the same way as a transcode node.
      '';
    };

    user = mkOption {
      type = types.str;
      default = "silo";
      description = "User account Silo runs as. It needs read access to your media.";
    };

    group = mkOption {
      type = types.str;
      default = "silo";
      description = "Group Silo runs as.";
    };

    extraGroups = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "media" ];
      description = "Extra groups for the Silo user, e.g. one that can read your media library.";
    };

    port = mkOption {
      type = types.port;
      default =
        if cfg.mode == "transcode" then
          8090
        else if cfg.mode == "proxy" then
          8082
        else
          8080;
      defaultText = literalExpression "8080 (8090 for transcode nodes, 8082 for proxy nodes)";
      description = "Port of the web app and API (`PORT`).";
    };

    jellyfinPort = mkOption {
      type = types.port;
      default = 8096;
      description = ''
        Port of the Jellyfin/Emby-compatible API (`JF_PORT`), for clients
        such as Infuse, Findroid and VidHub. Toggle it in the admin settings
        or with `settings.SILO_JELLYFIN_ENABLED`.
      '';
    };

    audiobookshelfPort = mkOption {
      type = types.port;
      default = 13378;
      description = "Port of the Audiobookshelf-compatible API (`ABS_PORT`).";
    };

    directUdpPort = mkOption {
      type = types.port;
      default = 8094;
      description = ''
        UDP port for direct client connections (`SILO_NET_DIRECT_UDP_PORT`),
        only opened in the firewall; Silo reads the value from its settings.
      '';
    };

    openFirewall = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Open the web, Jellyfin, Audiobookshelf and direct-connection ports,
        and mDNS (UDP 5353) for LAN discovery on API servers.
      '';
    };

    secretKeyFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      example = "/run/secrets/silo-secret-key";
      description = ''
        File holding `SECRET_KEY`, the master key that encrypts credentials
        Silo stores in its database (at least 32 characters; generate one with
        `openssl rand -base64 48`). Read through systemd credentials, so it
        may be owned by root.

        When `null`, a key is generated on first start at
        `${generatedSecretKey}`. **Back it up**: without it, the encrypted
        settings in a database backup cannot be read.
      '';
    };

    environmentFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      example = "/run/secrets/silo.env";
      description = ''
        An environment file for secrets you would rather not put in the Nix
        store, such as `SILO_TMDB_API_KEY` or `SILO_SMTP_PASSWORD`. Many
        variables also accept a `_FILE` variant naming a file to read.
      '';
    };

    settings = mkOption {
      type = types.submodule {
        freeformType = types.attrsOf (
          types.nullOr (
            types.oneOf [
              types.str
              types.int
              types.bool
              types.path
              (types.listOf (types.either types.str types.int))
            ]
          )
        );
      };
      default = { };
      example = literalExpression ''
        {
          SILO_SERVER_NAME = "Living room";
          SILO_PUBLIC_URL = "https://silo.example.com";
          SILO_TRUSTED_PROXIES = [ "127.0.0.1/32" "::1/128" ];
          SILO_LOG_LEVEL = "info";
          SILO_SIGNUP_ENABLED = false;
        }
      '';
      description = ''
        Environment variables for Silo. Most of Silo is configured in its admin
        interface; a setting given here instead is stored on every start and
        locked in the admin UI. See `.env.example` and
        `internal/config/env_settings.go` upstream for the full list. Booleans
        become `true`/`false`, lists are joined with commas, and `null` leaves
        a variable unset.
      '';
    };

    transcodeDir = mkOption {
      type = types.path;
      default = "/var/cache/silo/transcode";
      description = ''
        Scratch space for transcodes (`SILO_TRANSCODE_DIR`). Prepared
        downloads go to a sibling `silo-download-artifacts` directory. Put it
        on fast local storage, or a tmpfs if you have the RAM.
      '';
    };

    readWritePaths = mkOption {
      type = types.listOf types.path;
      default = [ ];
      example = [ "/srv/media" ];
      description = ''
        Paths outside Silo's state and cache directories that it may write to.
        The service runs with `ProtectSystem=strict`, so media is readable but
        read-only unless listed here (needed for features that write beside
        media, such as saving subtitles or artwork into library folders).
      '';
    };

    hardwareAcceleration = {
      enable = mkEnableOption ''
        hardware transcoding (VA-API, Quick Sync, NVENC). Gives Silo access to
        /dev/dri and the NVIDIA devices and adds it to the `video` and `render`
        groups. Also set up {option}`hardware.graphics` with the driver for
        your GPU (e.g. `intel-media-driver`, `vpl-gpu-rt` or the NVIDIA driver)
      '';
    };

    database = {
      createLocally = mkOption {
        type = types.bool;
        default = isServer;
        defaultText = literalExpression ''mode is "integrated" or "api"'';
        description = ''
          Run PostgreSQL with pgvector on this machine, and create the
          database, role and extensions Silo needs. Silo connects over the
          Unix socket with peer authentication, so there is no password.

          The PostgreSQL version follows {option}`services.postgresql.package`
          (by default chosen from `system.stateVersion`). Silo upstream ships
          PostgreSQL 18, and its backups run a PostgreSQL 18 `pg_dump`, which
          handles any older server.
        '';
      };

      name = mkOption {
        type = types.str;
        default = "silo";
        description = "Database name.";
      };

      user = mkOption {
        type = types.str;
        default = cfg.user;
        defaultText = literalExpression "config.services.silo.user";
        description = ''
          Database role. Must match the service user for peer authentication
          when the database is created locally.
        '';
      };

      socketDir = mkOption {
        type = types.str;
        default = "/run/postgresql";
        description = "Directory of the PostgreSQL Unix socket.";
      };

      urlFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        example = "/run/secrets/silo-database-url";
        description = ''
          File holding `DATABASE_URL` for an external PostgreSQL, used instead
          of the local one (`postgres://user:pass@host:5432/silo`). The
          database needs the `vector`, `citext` and `pg_trgm` extensions.
        '';
      };

      enableQueryStats = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Load `pg_stat_statements` in the local PostgreSQL, which Silo's
          admin insights read per-query timings from. Requires a PostgreSQL
          restart to toggle.
        '';
      };
    };

    redis = {
      createLocally = mkOption {
        type = types.bool;
        default = isServer;
        defaultText = literalExpression ''mode is "integrated" or "api"'';
        description = ''
          Run a Redis instance for Silo, reached over a Unix socket. Watch
          Party rooms need Redis; Meilisearch search uses it to share paging
          sessions. Silo runs without it otherwise.
        '';
      };

      urlFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = "File holding `REDIS_URL` for an external Redis, used instead of the local one.";
      };
    };

    meilisearch = {
      enable = mkEnableOption ''
        a local Meilisearch for catalog search, instead of PostgreSQL full-text
        search. Requires {option}`services.silo.meilisearch.masterKeyFile`
      '';

      masterKeyFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        example = "/run/secrets/meilisearch-master-key";
        description = ''
          File holding the Meilisearch master key (at least 16 bytes; e.g.
          `openssl rand -hex 32`). Used both to start Meilisearch and by Silo
          to reach it.
        '';
      };
    };

    transcodeNodes = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            url = mkOption {
              type = types.str;
              example = "http://gpu-1:8090";
              description = "URL the API server reaches this transcode node at.";
            };
            keyFile = mkOption {
              type = types.path;
              example = "/run/secrets/gpu-1-node-key";
              description = ''
                File holding the node's key. Generate one with
                `silo node-key generate --id <n>`; the number picks the node's
                id. The node itself gets the same key in
                {option}`services.silo.node.keyFile`.
              '';
            };
          };
        }
      );
      default = { };
      example = literalExpression ''
        {
          gpu-1 = {
            url = "http://gpu-1.lan:8090";
            keyFile = "/run/secrets/silo-gpu-1-node-key";
          };
        }
      '';
      description = ''
        Transcode nodes this API server declares (`SILO_TRANSCODE_NODES_FILE`),
        so they need no admin step to add or key. Nodes later removed from
        this set are released; an empty set leaves nodes added in the admin UI
        alone.
      '';
    };

    node = {
      coreUrl = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "http://192.168.1.10:8080";
        description = ''
          URL a transcode or proxy node reaches the main server at
          (`SILO_CORE_URL`). The node reads its FFmpeg path, directories and
          input paths from the main server, so use https:// or a network you
          trust, and mount media at the same paths as on the main server.
        '';
      };

      keyFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        example = "/run/secrets/silo-node-key";
        description = ''
          File holding the key the main server's admin nodes page issued for
          this node (`SILO_NODE_KEY_FILE`).
        '';
      };

      name = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Name this node registers under (`SILO_NODE_NAME`).";
      };

      publicUrl = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "http://192.168.1.20:8090";
        description = "URL clients and the main server reach this node at (`SILO_NODE_PUBLIC_URL`).";
      };
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      assertions = [
        {
          assertion = isNode -> (cfg.node.coreUrl != null && cfg.node.keyFile != null);
          message = ''services.silo: mode "${cfg.mode}" needs services.silo.node.coreUrl and services.silo.node.keyFile.'';
        }
        {
          assertion = isServer -> (cfg.database.createLocally || cfg.database.urlFile != null);
          message = "services.silo: set services.silo.database.urlFile or enable services.silo.database.createLocally.";
        }
        {
          assertion = !(cfg.database.createLocally && cfg.database.urlFile != null);
          message = "services.silo: database.urlFile and database.createLocally are mutually exclusive.";
        }
        {
          assertion = !(cfg.redis.createLocally && cfg.redis.urlFile != null);
          message = "services.silo: redis.urlFile and redis.createLocally are mutually exclusive.";
        }
        {
          assertion = cfg.meilisearch.enable -> cfg.meilisearch.masterKeyFile != null;
          message = "services.silo: meilisearch.enable needs meilisearch.masterKeyFile.";
        }
        {
          assertion = cfg.database.createLocally -> cfg.database.user == cfg.user;
          message = "services.silo: with a local database, database.user must equal user (peer authentication).";
        }
      ];

      users.users = mkIf (cfg.user == "silo") {
        silo = {
          isSystemUser = true;
          group = cfg.group;
          home = dataDir;
          extraGroups = cfg.extraGroups;
        };
      };
      users.groups = mkIf (cfg.group == "silo") { silo = { }; };

      networking.firewall = mkIf cfg.openFirewall {
        allowedTCPPorts = [
          cfg.port
        ]
        ++ lib.optionals isServer [
          cfg.jellyfinPort
          cfg.audiobookshelfPort
        ];
        allowedUDPPorts = [ cfg.directUdpPort ] ++ lib.optional isServer 5353;
      };

      systemd.tmpfiles.settings."10-silo" = {
        ${cfg.transcodeDir}.d = {
          inherit (cfg) user group;
          mode = "0750";
        };
      };

      systemd.services.silo = {
        description = "Silo media server" + lib.optionalString isNode " (${cfg.mode} node)";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
        ]
        ++ lib.optional cfg.database.createLocally "postgresql.target"
        ++ lib.optional cfg.redis.createLocally "redis-silo.service"
        ++ lib.optional cfg.meilisearch.enable "meilisearch.service";
        requires =
          lib.optional cfg.database.createLocally "postgresql.target"
          ++ lib.optional cfg.redis.createLocally "redis-silo.service"
          ++ lib.optional cfg.meilisearch.enable "meilisearch.service";

        environment = lib.filterAttrs (_: v: v != null) (
          lib.mapAttrs (_: v: if v == null then null else toEnvValue v) (
            {
              MODE = cfg.mode;
              PORT = toString cfg.port;
              HOME = dataDir;
              SILO_TRANSCODE_DIR = cfg.transcodeDir;
              # Silo checks for updates and installs plugins itself; keep the
              # plugin cache with the rest of its state.
              SILO_PLUGIN_CACHE_DIR = "${dataDir}/plugins";
            }
            // lib.optionalAttrs isServer {
              JF_PORT = toString cfg.jellyfinPort;
              ABS_PORT = toString cfg.audiobookshelfPort;
              SECRET_KEY_FILE = if cfg.secretKeyFile != null then "%d/secret-key" else generatedSecretKey;
              DATABASE_URL = if cfg.database.createLocally then dbURL else null;
              DATABASE_URL_FILE = if cfg.database.urlFile != null then "%d/database-url" else null;
              REDIS_URL = if cfg.redis.createLocally then "unix://${redisServer.unixSocket}" else null;
              REDIS_URL_FILE = if cfg.redis.urlFile != null then "%d/redis-url" else null;
              SILO_TRANSCODE_NODES_FILE = if cfg.transcodeNodes != { } then transcodeNodesFile else null;
            }
            // lib.optionalAttrs (isServer && cfg.meilisearch.enable) {
              SILO_SEARCH_PROVIDER = "meilisearch";
              SILO_MEILISEARCH_URL = "http://${config.services.meilisearch.listenAddress}:${toString config.services.meilisearch.listenPort}";
              SILO_MEILISEARCH_API_KEY_FILE = "%d/meilisearch-key";
            }
            // lib.optionalAttrs isNode {
              SILO_CORE_URL = cfg.node.coreUrl;
              SILO_NODE_KEY_FILE = "%d/node-key";
              SILO_NODE_NAME = cfg.node.name;
              SILO_NODE_PUBLIC_URL = cfg.node.publicUrl;
            }
            // cfg.settings
          )
        );

        # Generate SECRET_KEY on first start when none is supplied.
        preStart = lib.optionalString (isServer && cfg.secretKeyFile == null) ''
          if [ ! -s ${generatedSecretKey} ]; then
            echo "Generating SECRET_KEY at ${generatedSecretKey}; back this file up."
            (umask 077; ${lib.getExe' pkgs.coreutils "head"} -c 48 /dev/urandom \
              | ${lib.getExe' pkgs.coreutils "base64"} -w0 > ${generatedSecretKey}.tmp)
            mv ${generatedSecretKey}.tmp ${generatedSecretKey}
          fi
        '';

        serviceConfig = {
          Type = "simple";
          ExecStart = lib.getExe cfg.package;
          User = cfg.user;
          Group = cfg.group;
          SupplementaryGroups =
            lib.optional cfg.redis.createLocally redisServer.group
            ++ lib.optionals cfg.hardwareAcceleration.enable [
              "video"
              "render"
            ];
          EnvironmentFile = lib.optional (cfg.environmentFile != null) cfg.environmentFile;
          LoadCredential =
            lib.optional (isServer && cfg.secretKeyFile != null) "secret-key:${cfg.secretKeyFile}"
            ++ lib.optional (cfg.database.urlFile != null) "database-url:${cfg.database.urlFile}"
            ++ lib.optional (cfg.redis.urlFile != null) "redis-url:${cfg.redis.urlFile}"
            ++ lib.optional cfg.meilisearch.enable "meilisearch-key:${cfg.meilisearch.masterKeyFile}"
            ++ lib.optional (isNode && cfg.node.keyFile != null) "node-key:${cfg.node.keyFile}"
            ++ lib.optionals isServer (
              lib.mapAttrsToList (name: node: "${nodeCredential name}:${node.keyFile}") cfg.transcodeNodes
            );

          # /var/lib/silo is where Silo keeps artwork, the user database,
          # plugins and the Jellyfin Web install; it also reads an optional
          # .env from its working directory.
          StateDirectory = "silo";
          StateDirectoryMode = "0750";
          CacheDirectory = "silo";
          CacheDirectoryMode = "0750";
          WorkingDirectory = dataDir;
          UMask = "0027";

          Restart = "on-failure";
          RestartSec = "5s";
          # Let in-flight playback drain (SILO_SHUTDOWN_DELAY).
          TimeoutStopSec = "90s";
          LimitNOFILE = 65536;

          # Hardening. MemoryDenyWriteExecute stays off: the Jellyfin Web
          # installer runs Node.js, whose JIT needs W+X pages.
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = "read-only";
          ReadWritePaths = [ cfg.transcodeDir ] ++ cfg.readWritePaths;
          PrivateTmp = true;
          PrivateDevices = !cfg.hardwareAcceleration.enable;
          DeviceAllow = lib.optionals cfg.hardwareAcceleration.enable [
            "char-drm rw"
            "char-nvidia-frontend rw"
            "char-nvidia-uvm rw"
            "char-nvidia-caps rw"
            "char-nvidiactl rw"
          ];
          DevicePolicy = if cfg.hardwareAcceleration.enable then "closed" else "auto";
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectProc = "invisible";
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          LockPersonality = true;
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_INET6"
            "AF_NETLINK"
          ];
          SystemCallArchitectures = "native";
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
          ];
          CapabilityBoundingSet = "";
        };
      };
    }

    (mkIf cfg.database.createLocally {
      services.postgresql = {
        enable = true;
        extensions = ps: [ ps.pgvector ];
        ensureDatabases = [ cfg.database.name ];
        ensureUsers = [
          {
            name = cfg.database.user;
            ensureDBOwnership = true;
            ensureClauses.login = true;
          }
        ];
        settings = mkIf cfg.database.enableQueryStats {
          shared_preload_libraries = [ "pg_stat_statements" ];
        };
      };

      systemd.services.postgresql-setup.serviceConfig.ExecStartPost = [
        ''${lib.getExe' config.services.postgresql.package "psql"} -v ON_ERROR_STOP=1 -d "${cfg.database.name}" -f "${setupSQL}"''
      ];
    })

    (mkIf cfg.redis.createLocally {
      services.redis.servers.silo = {
        enable = true;
        # Unix socket only.
        port = 0;
      };
    })

    (mkIf cfg.meilisearch.enable {
      services.meilisearch = {
        enable = true;
        inherit (cfg.meilisearch) masterKeyFile;
        settings.env = lib.mkDefault "production";
      };
    })
  ]);

  meta.maintainers = [ ];
}
