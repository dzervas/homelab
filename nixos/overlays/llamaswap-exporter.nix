# Prometheus metrics from llama-swap's activity API (/api/metrics/activity and /api/metrics/stats): per-request
# decode/prefill speed, time to first token, context size, cache and speculative-draft token counts. llama-swap's
# own /metrics only covers the machine (checked up to v278).
# A single script with no packaging of its own.
{
  fetchFromGitHub,
  lib,
  python3Packages,
}:
python3Packages.buildPythonApplication {
  pname = "llamaswap-exporter";
  version = "0-unstable-2026-11-21";
  format = "other";

  src = fetchFromGitHub {
    owner = "funkasaur";
    repo = "llamaswap-exporter";
    rev = "a63ffb683519278016bc44d3ae0b7b7cc40c984a";
    hash = "sha256-fNecQRH0FF49rZxw7MpTDzH8ZPMz/4ckMCYL/OgXh6o=";
  };

  patches = [ ./llamaswap-exporter-drafts.patch ];

  dependencies = [ python3Packages.prometheus-client ];

  checkPhase = ''
    runHook preCheck
    python -m unittest discover
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 llamaswap_exporter.py $out/bin/llamaswap-exporter
    runHook postInstall
  '';

  meta = {
    description = "Prometheus exporter for llama-swap per-request metrics";
    homepage = "https://github.com/funkasaur/llamaswap-exporter";
    license = lib.licenses.mit;
    mainProgram = "llamaswap-exporter";
  };
}
