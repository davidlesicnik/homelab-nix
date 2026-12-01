{ config, ... }:
{
  sops.secrets."wrench/lubelogger_api_key" = {
    sopsFile = ./secrets.yaml;
    key = "lubelogger_api_key";
  };

  sops.templates."wrench.env" = {
    content = ''
      LUBELOGGER_API_KEY=${config.sops.placeholder."wrench/lubelogger_api_key"}
    '';
    owner = "containers";
    group = "containers";
    mode = "0400";
    restartUnits = [ "podman-wrench.service" ];
  };

  virtualisation.oci-containers.containers.wrench = {
    imageManifest = ./Dockerfile;
    networks = [ "proxy" ];
    environment = {
      WRENCH_PUBLIC_URL = "https://wrench.lesicnik.eu";
      AUTHELIA_URL = "https://login.lesicnik.eu";
      AUTHELIA_GROUP = "admins";
      LUBELOGGER_URL = "https://fuel.lesicnik.eu";
    };
    environmentFiles = [ config.sops.templates."wrench.env".path ];
    labels."dockhand.url" = "https://wrench.lesicnik.eu";
    healthcheck.command = [
      "node"
      "--eval"
      "fetch('http://127.0.0.1:8080/api/vehicles', { signal: AbortSignal.timeout(6000) }).then(response => { process.exitCode = response.status === 401 ? 0 : 1 })"
    ];
  };

  systemd.services.podman-wrench = {
    requires = [ "sops-install-secrets.service" ];
    after = [ "sops-install-secrets.service" ];
  };
}
