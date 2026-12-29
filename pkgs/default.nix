# The Silo package set. Used by both the flake's `packages` output and its
# overlay, so `pkgs.silo-server` and friends resolve against whichever nixpkgs
# instance they end up in.
{ pkgs }:
let
  inherit (pkgs) lib;
  callPackage = lib.callPackageWith (pkgs // silo);

  silo = {
    # The pinned upstream source and version shared by every Silo derivation.
    silo-source = callPackage ./silo-source.nix { };

    # Silo's FFmpeg: jellyfin-ffmpeg plus Silo's filters (silo_tonemap*,
    # silo_scale*, silo_subtitles_*) and codec patches, built from source.
    silo-ffmpeg = callPackage ./silo-ffmpeg.nix { };

    # The React web app that the server embeds with go:embed.
    silo-web = callPackage ./silo-web.nix { };

    # The full server: API, scanner, workers, web app, Jellyfin/ABS compat.
    silo-server = callPackage ./silo-server.nix { ffmpeg = silo.silo-ffmpeg; };

    # The cgo-free transcode/proxy node build (-tags silo_node): no libvips,
    # no web app. Also cross-compiles cleanly to darwin.
    silo-node = callPackage ./silo-server.nix {
      nodeOnly = true;
      ffmpeg = silo.silo-ffmpeg;
    };
  };
in
silo
