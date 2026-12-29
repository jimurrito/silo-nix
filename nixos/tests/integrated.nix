# A single integrated Silo server with local PostgreSQL (pgvector), Redis and
# Meilisearch, all wired up by the module.
{ self }:
{ pkgs, ... }:
{
  name = "silo-integrated";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ self.nixosModules.silo ];

      virtualisation = {
        memorySize = 3072;
        cores = 2;
        diskSize = 4096;
      };

      services.silo = {
        enable = true;
        openFirewall = true;
        meilisearch = {
          enable = true;
          masterKeyFile = "${pkgs.writeText "meili-key" "0123456789abcdef0123456789abcdef"}";
        };
        settings = {
          SILO_SERVER_NAME = "NixOS test";
          SILO_LOG_LEVEL = "debug";
        };
      };

      environment.systemPackages = [ pkgs.jq ];
    };

  testScript = ''
    import json

    machine.wait_for_unit("postgresql.target")
    machine.wait_for_unit("redis-silo.service")
    machine.wait_for_unit("meilisearch.service")
    machine.wait_for_unit("silo.service")

    with subtest("migrations ran and the API is up"):
        # Silo migrates before it listens.
        machine.wait_for_open_port(8080, timeout=600)
        machine.wait_until_succeeds("curl -fsS http://localhost:8080/api/v1/health", timeout=300)

    with subtest("generated SECRET_KEY is private to silo"):
        machine.succeed("test -s /var/lib/silo/secret-key")
        machine.succeed("test \"$(stat -c '%U %a' /var/lib/silo/secret-key)\" = 'silo 600'")

    with subtest("pgvector and friends are installed"):
        exts = machine.succeed(
            "sudo -u postgres psql -tAd silo -c 'SELECT extname FROM pg_extension ORDER BY 1'"
        ).split()
        for ext in ["citext", "pg_trgm", "vector"]:
            assert ext in exts, f"{ext} missing from {exts}"

    with subtest("embedded web app is served"):
        html = machine.succeed("curl -fsS http://localhost:8080/")
        assert "<html" in html.lower(), html[:200]

    with subtest("Jellyfin-compatible API answers"):
        machine.wait_for_open_port(8096)
        info = json.loads(machine.succeed("curl -fsS http://localhost:8096/System/Info/Public"))
        print(info)
        assert "Version" in info, info

    with subtest("Audiobookshelf-compatible API answers"):
        machine.wait_for_open_port(13378)
        machine.succeed("curl -fsS http://localhost:13378/ping")

    with subtest("silo uses silo-ffmpeg"):
        # The ffmpeg on the running server's PATH (set by the package wrapper).
        out = machine.succeed(
            "export $(tr '\\0' '\\n' < /proc/$(systemctl show -P MainPID silo)/environ | grep ^PATH=); "
            "ffmpeg -hide_banner -version; ffmpeg -hide_banner -filters"
        )
        assert "silo" in out.splitlines()[0], out.splitlines()[0]
        assert "silo_tonemap" in out

    with subtest("restart keeps state"):
        key = machine.succeed("cat /var/lib/silo/secret-key")
        machine.systemctl("restart silo.service")
        machine.wait_until_succeeds("curl -fsS http://localhost:8080/api/v1/health", timeout=300)
        assert key == machine.succeed("cat /var/lib/silo/secret-key")

    machine.log(machine.succeed("journalctl -u silo.service --no-pager | tail -n 60"))
  '';
}
