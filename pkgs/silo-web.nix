# Silo's React web app (web/), built with Vite. The server embeds the result
# (web/dist) with go:embed, so this is a build input of silo-server rather
# than something deployed on its own.
{
  lib,
  stdenvNoCC,
  silo-source,
  nodejs_24,
  pnpm_10,
  fetchPnpmDeps,
  pnpmConfigHook,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "silo-web";
  inherit (silo-source) version;

  # The whole tree, not just web/: the build reads the v2 contract fixtures
  # (contracts/api/v2/fixtures) and design schemas (docs/design/schemas)
  # from beside it.
  src = silo-source;
  sourceRoot = "${finalAttrs.src.name}/web";

  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs)
      pname
      version
      src
      sourceRoot
      ;
    pnpm = pnpm_10;
    fetcherVersion = 5;
    hash = "sha256-2xX3LyqnzbQ9AjDIPPz2S+dVDQyO0QYiqDr8lRXeuPc=";
  };

  nativeBuildInputs = [
    nodejs_24
    pnpm_10
    pnpmConfigHook
  ];

  env = {
    NODE_ENV = "production";
    # Vite's bundle-budget plugin and friends print progress for a TTY only.
    CI = "true";
  };

  buildPhase = ''
    runHook preBuild

    # `pnpm run build` is `typecheck && vite build`. The typecheck runs tsrs,
    # a prebuilt native binary that cannot execute in the sandbox (and only
    # checks types). Bundle directly; type errors would fail upstream CI first.
    pnpm exec vite build

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    cp -r dist $out
    runHook postInstall
  '';

  meta = {
    description = "Web app for the Silo media server";
    homepage = "https://github.com/Silo-Server/silo-server";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.all;
  };
})
