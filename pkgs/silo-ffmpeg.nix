# Silo's FFmpeg, built from source.
#
# Upstream (github.com/Silo-Server/silo-ffmpeg) is an overlay on a pinned
# jellyfin-ffmpeg tag: it copies Silo's filters into libavfilter, registers
# them in configure/Makefile/allfilters.c and applies a series of codec
# patches. nixpkgs already packages jellyfin-ffmpeg at the same tag with the
# GPU paths Silo uses (VA-API, libvpl/QSV, NVENC/NVDEC with cuda-llvm,
# OpenCL, Vulkan/libplacebo), so we run the same overlay script on top of it.
{
  lib,
  jellyfin-ffmpeg,
  ffmpeg_8-full,
  nv-codec-headers-13,
  fetchFromGitHub,
  python3,
}:
let
  siloFfmpegVersion = "8.1.3-silo8";
  # JELLYFIN_FFMPEG_TAG in the overlay's UPSTREAM.env.
  jellyfinBase = "8.1.3-2";

  overlaySrc = fetchFromGitHub {
    owner = "Silo-Server";
    repo = "silo-ffmpeg";
    # v8.1.3-silo8
    rev = "60dc9850fa8b7e6255a9035b2fe78553edf81b51";
    hash = "sha256-muhuu0PbZg1vYlSQyMknWg0CYDbFe7N/Er+GYoBb3Ks=";
  };

  # Silo's CUDA filters use driver API entry points (cuMemHostAlloc,
  # CUDA_ARRAY3D_SURFACE_LDST) that only nv-codec-headers 13 declares; the
  # upstream release builds against n13.0.19.1. nixpkgs' FFmpeg 8 defaults
  # to the 12.x headers.
  base = jellyfin-ffmpeg.override {
    ffmpeg_8-full = ffmpeg_8-full.override { nv-codec-headers-12 = nv-codec-headers-13; };
  };
in
# Refuse to build on a different jellyfin-ffmpeg so an unrelated nixpkgs bump
# cannot silently mis-apply the overlay.
assert lib.assertMsg (jellyfinBase == jellyfin-ffmpeg.version) ''
  silo-ffmpeg ${siloFfmpegVersion} is an overlay on jellyfin-ffmpeg ${jellyfinBase},
  but this nixpkgs has jellyfin-ffmpeg ${jellyfin-ffmpeg.version}. Bump the overlay.
'';
base.overrideAttrs (
  old:
  let
    enabled = feature: lib.elem "--enable-${feature}" old.configureFlags;
  in
  {
    pname = "silo-ffmpeg";
    # `version` stays jellyfin-ffmpeg's (it sets the library ABI); the Silo
    # suffix goes in --extra-version below, as upstream's release build does.

    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ python3 ];

    configureFlags = (lib.remove "--extra-version=Jellyfin" old.configureFlags) ++ [
      "--extra-version=silo${lib.last (lib.splitString "-silo" siloFfmpegVersion)}"
    ];

    postPatch = ''
      ${old.postPatch or ""}

      # apply-overlay.sh resolves its own repo root, so give it a writable copy.
      cp -r --no-preserve=mode ${overlaySrc} "$NIX_BUILD_TOP/silo-ffmpeg-overlay"
      bash "$NIX_BUILD_TOP/silo-ffmpeg-overlay/scripts/apply-overlay.sh" "$PWD"
    '';

    # The overlay registers the filters in configure; make sure they made it
    # into this build rather than being dropped for a missing dependency.
    doInstallCheck = true;
    postInstallCheck = ''
      ${old.postInstallCheck or ""}
      filters="$("$bin/bin/ffmpeg" -hide_banner -filters)"
      for f in silo_tonemap silo_scale \
        ${lib.optionalString (enabled "opencl") "silo_tonemap_opencl silo_scale_opencl"} \
        ${lib.optionalString (enabled "cuda-llvm") "silo_tonemap_cuda silo_scale_cuda silo_subtitles_cuda"}; do
        if ! grep -qw "$f" <<<"$filters"; then
          echo "silo-ffmpeg: filter $f is missing from the build" >&2
          exit 1
        fi
      done
    '';

    passthru = (old.passthru or { }) // {
      inherit overlaySrc siloFfmpegVersion;
    };

    meta = old.meta // {
      description = "FFmpeg with Silo's tone-mapping, scaling and subtitle filters (jellyfin-ffmpeg overlay)";
      homepage = "https://github.com/Silo-Server/silo-ffmpeg";
      changelog = "https://github.com/Silo-Server/silo-ffmpeg/releases/tag/v${siloFfmpegVersion}";
      # Built with --enable-gpl --enable-version3 like upstream's release.
      license = lib.licenses.gpl3Plus;
      maintainers = [ ];
    };
  }
)
