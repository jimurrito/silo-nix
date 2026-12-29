# The pinned Silo source shared by silo-web, silo-server and silo-node.
# Bump with ./update.sh (see README).
{ fetchFromGitHub }:
let
  version = "0.24.0";
  rev = "582e67139fdba9f289af5cff67d28efc2e780724";
in
fetchFromGitHub {
  owner = "Silo-Server";
  repo = "silo-server";
  inherit rev;
  hash = "sha256-xy4Uk7T0fswqvS6Jag7SrMnAKyCc+1FlsLMYfJhEjgU=";
  passthru = {
    inherit version rev;
    # Upstream stamps this into the admin Build panel; a reproducible build
    # uses the tag's commit date rather than the time of the build.
    date = "2026-12-29T18:33:33Z";
  };
}
