{
  description = "Nix packaging, NixOS module and VM tests for Silo, the self-hosted media server";

  inputs = {
    # Silo tracks the newest Go (go.mod wants 1.27.5) and libvips 8.19, which
    # only nixos-unstable carries at the moment.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;

      # Silo upstream builds for linux amd64/arm64 (plus a darwin transcode
      # node, which is cross-compiled; see packages.silo-node).
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];

      forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      overlays.default = final: prev: import ./pkgs { pkgs = final; };

      packages = forAllSystems (
        pkgs:
        let
          silo = import ./pkgs { inherit pkgs; };
        in
        silo
        // {
          default = silo.silo-server;
        }
      );

      nixosModules = {
        silo = import ./nixos/module.nix { inherit self; };
        default = self.nixosModules.silo;
      };

      checks = forAllSystems (
        pkgs:
        let
          packages = self.packages.${pkgs.stdenv.hostPlatform.system};
        in
        {
          inherit (packages)
            silo-server
            silo-node
            silo-ffmpeg
            ;
          nixos-integrated = pkgs.testers.runNixOSTest (
            import ./nixos/tests/integrated.nix { inherit self; }
          );
          nixos-transcode-node = pkgs.testers.runNixOSTest (
            import ./nixos/tests/transcode-node.nix { inherit self; }
          );
        }
      );

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.curl
            pkgs.jq
            pkgs.nixfmt
            pkgs.nvd
          ];
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
