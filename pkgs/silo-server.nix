# The Silo server, and (nodeOnly = true) its cgo-free transcode/proxy node.
{
  lib,
  stdenv,
  buildGoModule,
  silo-source,
  silo-web,
  silo-ffmpeg,
  pkg-config,
  vips,
  libwebp,
  makeWrapper,
  makeFontsConf,
  # Runtime tools the server shells out to.
  postgresql_18,
  tesseract,
  git,
  nodejs_24,
  noto-fonts,
  noto-fonts-cjk-sans,
  nixosTests ? { },

  # Build the node binary (-tags silo_node): playback/transcode and proxy
  # roles only. No cgo, no libvips, no embedded web app, no database.
  nodeOnly ? false,
  # FFmpeg the server prefers over anything on PATH. Silo's own build has the
  # silo_* tone-mapping filters; jellyfin-ffmpeg works too, with fallbacks.
  # Passed explicitly by pkgs/default.nix: callPackage would otherwise
  # supply pkgs.ffmpeg here and silently override the default.
  ffmpeg ? silo-ffmpeg,
  # OCR for image subtitles (PGS/VobSub -> text). The Docker image ships
  # English data only; tesseract here carries every language.
  withTesseract ? !nodeOnly,
  # Fonts for burning in text subtitles, matching the image's
  # fonts-noto-core and fonts-noto-cjk.
  fonts ? [
    noto-fonts
    noto-fonts-cjk-sans
  ],
}:
let
  pname = if nodeOnly then "silo-node" else "silo-server";
  inherit (silo-source) version rev date;

  buildinfo = "github.com/Silo-Server/silo-server/internal/buildinfo";

  runtimePath = [
    ffmpeg.bin
  ]
  ++ lib.optionals (!nodeOnly) [
    # Backups run pg_dump/pg_restore, which must be at least the server's
    # major version; Silo targets PostgreSQL 18.
    postgresql_18
    # The Jellyfin Web compat installer clones and builds jellyfin-web.
    git
    nodejs_24
  ]
  ++ lib.optional withTesseract tesseract;
in
buildGoModule (finalAttrs: {
  inherit pname version;

  src = silo-source;

  vendorHash = "sha256-rq7hKP5UrOr2yXgGKUjLxz/ASarJW7cn0WcymFVjkN0=";

  # Only the server binary; cmd/ also holds benchmarks and code generators.
  subPackages = [ "cmd/silo" ];

  tags = lib.optional nodeOnly "silo_node";

  env.CGO_ENABLED = if nodeOnly then "0" else "1";

  nativeBuildInputs = [ makeWrapper ] ++ lib.optional (!nodeOnly) pkg-config;
  # internal/imageutil asks pkg-config for vips and libwebp.
  buildInputs = lib.optionals (!nodeOnly) [
    vips
    libwebp
  ];

  ldflags = [
    "-s"
    "-w"
    "-X ${buildinfo}.revisionOverride=${rev}"
    "-X ${buildinfo}.dirtyOverride=false"
    "-X ${buildinfo}.builtAtOverride=${date}"
    "-X ${buildinfo}.versionOverride=${version}"
  ];

  postPatch = ''
    # Silo looks for its FFmpeg at /opt/silo-ffmpeg (the image's location) and
    # then jellyfin-ffmpeg's Debian path before PATH. Point the first at the
    # store so a configured "/opt/silo-ffmpeg/bin/ffmpeg" keeps resolving too.
    substituteInPlace internal/playback/remux.go \
      --replace-fail '"/opt/silo-ffmpeg/bin/ffmpeg"' '"${lib.getExe' ffmpeg.bin "ffmpeg"}"'
  '';

  preBuild = lib.optionalString (!nodeOnly) ''
    # web/embed.go embeds web/dist; the frontend is its own derivation.
    rm -rf web/dist
    cp -r ${silo-web} web/dist
    chmod -R u+w web/dist
  '';

  # The Go suite needs PostgreSQL, Redis, FFmpeg fixtures and network access
  # in many packages; upstream runs it in CI. The NixOS tests in this flake
  # exercise the built server end to end instead.
  doCheck = false;

  postInstall = ''
    wrapProgram $out/bin/silo \
      --prefix PATH : ${lib.makeBinPath runtimePath} \
      ${lib.optionalString (!nodeOnly && fonts != [ ])
        "--set-default FONTCONFIG_FILE ${makeFontsConf { fontDirectories = fonts; }}"
      }
  '';

  passthru = {
    inherit ffmpeg;
    web = silo-web;
    tests = lib.optionalAttrs (nixosTests ? silo) nixosTests.silo;
  };

  meta = {
    description =
      if nodeOnly then
        "Transcode and proxy node for the Silo media server"
      else
        "Self-hosted media server for films, series, audiobooks, ebooks, podcasts and manga";
    longDescription = ''
      Silo plays films, series, audiobooks, ebooks, podcasts and manga from one
      catalog, with direct play, remux and hardware transcoding (VA-API, Quick
      Sync, NVENC), household profiles, and a Jellyfin/Emby-compatible API for
      existing clients.
    '';
    homepage = "https://siloserver.org";
    downloadPage = "https://github.com/Silo-Server/silo-server";
    changelog = "https://github.com/Silo-Server/silo-server/releases/tag/v${version}";
    # AGPL-3.0-or-later with a platform library exception (PLATFORM-EXCEPTION.md).
    license = lib.licenses.agpl3Plus;
    mainProgram = "silo";
    platforms = if nodeOnly then lib.platforms.unix else lib.platforms.linux;
    maintainers = [ ];
  };
})
