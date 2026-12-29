# A main server that declares a transcode node (services.silo.transcodeNodes)
# and the node itself (mode = "transcode"), sharing one pre-generated key.
{ self }:
{ pkgs, lib, ... }:
let
  # A test-only key in the canonical form `silo node-key generate --id 7` prints.
  nodeKey = pkgs.writeText "node-key" "snk1_7_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
in
{
  name = "silo-transcode-node";

  nodes = {
    server =
      { ... }:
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
          redis.createLocally = false;
          transcodeNodes.node1 = {
            url = "http://node:8090";
            keyFile = "${nodeKey}";
          };
        };
      };

    node =
      { ... }:
      {
        imports = [ self.nixosModules.silo ];
        virtualisation.memorySize = 1536;
        services.silo = {
          enable = true;
          mode = "transcode";
          openFirewall = true;
          node = {
            coreUrl = "http://server:8080";
            keyFile = "${nodeKey}";
            name = "node1";
            publicUrl = "http://node:8090";
          };
        };
      };
  };

  testScript = ''
    start_all()

    with subtest("node uses the slim build and opens no database"):
        node.succeed("systemctl show -P ExecStart silo | grep -q silo-node")
        node.fail("systemctl list-unit-files postgresql.service | grep -q postgresql")

    with subtest("server comes up and declares the node"):
        server.wait_for_unit("silo.service")
        server.wait_for_open_port(8080, timeout=600)
        server.wait_until_succeeds("curl -fsS http://localhost:8080/api/v1/health", timeout=300)
        server.wait_until_succeeds(
            "sudo -u postgres psql -tAd silo -c \"SELECT url FROM stream_nodes WHERE id = 7\" | grep -qx http://node:8090",
            timeout=120,
        )

    with subtest("node authenticates against the server and listens"):
        node.wait_for_unit("silo.service")
        node.wait_until_succeeds(
            "journalctl -u silo.service | grep -q \"the main server applied this node's declaration node_id=7\"",
            timeout=300,
        )
        node.wait_for_open_port(8090, timeout=300)
        server.wait_until_succeeds("curl -fsS http://node:8090/api/v1/health", timeout=120)

    node.log(node.succeed("journalctl -u silo.service --no-pager | tail -n 40"))
    server.log(server.succeed("journalctl -u silo.service --no-pager | tail -n 40"))
  '';
}
