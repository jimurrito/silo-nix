# Silo configuration for the interactive test VM (nixosConfigurations.test-vm),
# layered on jimurrito/nixos-test-vm's baselineConfig. Run it with
#
#   nix run .#nixosConfigurations.test-vm.config.system.build.vm
#
# or `nixos-test-vm .#test-vm`, then open http://localhost:8080 on the host.
{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  mediaRoot = "/srv/media";
  ffmpeg = lib.getExe' config.services.silo.package.ffmpeg.bin "ffmpeg";
in
{
  imports = [ self.nixosModules.silo ];

  # Only the VM variant (system.build.vm) is meant to run, and it brings its
  # own disk and kernel loading. These stubs let `nix flake check` evaluate the
  # plain system too, which would otherwise want a bootloader and root fs.
  boot.loader.grub.enable = lib.mkDefault false;
  fileSystems."/" = lib.mkDefault {
    device = "none";
    fsType = "tmpfs";
  };

  services.silo = {
    enable = true;
    openFirewall = true;
    extraGroups = [ "media" ];
    settings = {
      SILO_SERVER_NAME = "Silo test VM";
      SILO_LOG_LEVEL = "debug";
    };
    # Search through Meilisearch, so that path gets exercised too. A fixed key
    # is fine in a throwaway VM; never do this on a real server.
    meilisearch = {
      enable = true;
      masterKeyFile = "${pkgs.writeText "silo-test-vm-meili-key" "silo-test-vm-meilisearch-master-key"}";
    };
  };

  # A small library to point a Silo library at during onboarding: one SDR
  # H.264 film and one HDR10 HEVC film (exercises silo_tonemap when it is
  # transcoded), plus a two-episode series. Generated once with silo-ffmpeg.
  users.groups.media = { };
  systemd.tmpfiles.settings."10-silo-test-media".${mediaRoot}.d = {
    user = "root";
    group = "media";
    mode = "2775";
  };
  systemd.services.silo-test-media = {
    description = "Generate sample media for the Silo test VM";
    wantedBy = [ "multi-user.target" ];
    before = [ "silo.service" ];
    unitConfig.ConditionPathExists = "!${mediaRoot}/.generated";
    serviceConfig = {
      Type = "oneshot";
      Group = "media";
      UMask = "0002";
    };
    script = ''
      set -eu
      gen() { ${ffmpeg} -hide_banner -loglevel error -y "$@"; }
      tone='sine=frequency=440:sample_rate=48000'

      mkdir -p "${mediaRoot}/movies/Test Pattern (2026)" \
               "${mediaRoot}/movies/HDR Test Pattern (2026)" \
               "${mediaRoot}/tv/Silo Test Show (2026)/Season 01"

      gen -f lavfi -i "testsrc2=size=1280x720:rate=24:duration=30" -f lavfi -i "$tone:duration=30" \
        -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest \
        "${mediaRoot}/movies/Test Pattern (2026)/Test Pattern (2026).mkv"

      gen -f lavfi -i "smptehdbars=size=1280x720:rate=24:duration=20" -f lavfi -i "$tone:duration=20" \
        -vf "format=yuv420p10le" -c:v libx265 -preset ultrafast \
        -x265-params "hdr10=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400" \
        -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc \
        -tag:v hvc1 -c:a aac -shortest \
        "${mediaRoot}/movies/HDR Test Pattern (2026)/HDR Test Pattern (2026).mp4"

      for ep in 1 2; do
        gen -f lavfi -i "mandelbrot=size=854x480:rate=24" -f lavfi -i "$tone:duration=15" -t 15 \
          -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest \
          "${mediaRoot}/tv/Silo Test Show (2026)/Season 01/Silo Test Show (2026) - S01E0$ep.mkv"
      done

      touch "${mediaRoot}/.generated"
    '';
  };

  # Reach the VM's Silo from the host at the same ports.
  virtualisation.vmVariant.virtualisation.forwardPorts =
    map
      (port: {
        from = "host";
        host.port = port;
        guest.port = port;
      })
      [
        config.services.silo.port
        config.services.silo.jellyfinPort
        config.services.silo.audiobookshelfPort
      ];

  environment.systemPackages = [
    config.services.silo.package
    pkgs.curl
    pkgs.jq
  ];

  # Shown on the auto-login console.
  users.motd = ''

    Silo test VM
      Web UI:          http://localhost:${toString config.services.silo.port}   (also from the host)
      Jellyfin API:    http://localhost:${toString config.services.silo.jellyfinPort}
      Sample media:    ${mediaRoot}/movies, ${mediaRoot}/tv
      Logs:            journalctl -u silo -f
      Quit:            qqq

  '';
}
