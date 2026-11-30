{
  config,
  pkgs,
  ...
}:
let
  containerUser = config.users.users.containers;
  userManager = "user@${toString containerUser.uid}.service";
  networkUnit = "podman-network-opengym.service";
  resolverSetup = pkgs.writeShellScript "opengym-podman-resolver.envsh" ''
    # Nginx resolves the API on each request. Use Podman's network DNS.
    RESOLVER="$(awk '$1 == "nameserver" { print $2; exit }' /etc/resolv.conf)"
    test -n "$RESOLVER"
    export RESOLVER
  '';
in
{
  virtualisation.oci-containers.containers = {
    opengym-web = {
      imageManifest = ./Dockerfile;
      dependsOn = [ "opengym-api" ];
      networks = [ "proxy" "opengym" ];
      environment = {
        BACKEND = "opengym-api";
        NGINX_PORT = "8080";
        # Caddy sets this header from the peer address before forwarding.
        CF_CONNECTING_IP = "$http_cf_connecting_ip";
      };
      volumes = [ "${resolverSetup}:/docker-entrypoint.d/15-podman-resolver.envsh:ro" ];
      labels."dockhand.url" = "https://gym.lesicnik.eu";
      healthcheck.command = [
        "wget"
        "-q"
        "-O"
        "/dev/null"
        "http://127.0.0.1:8080/api/health"
      ];
    };

    opengym-api = {
      imageManifest = ./api.Dockerfile;
      networks = [ "opengym" ];
      environment = {
        RP_ID = "gym.lesicnik.eu";
        ORIGIN = "https://gym.lesicnik.eu";
        DATA_DIR = "/data";
        TRUST_PROXY = "1";
        INVITE_ONLY = "1";
        FIRST_USER_ADMIN = "1";
        ALLOW_GUEST = "0";
      };
      volumes = [ "opengym-data:/data" ];
      healthcheck.command = [
        "wget"
        "-q"
        "-O"
        "/dev/null"
        "http://127.0.0.1:3000/api/health"
      ];
    };
  };

  systemd.services = {
    podman-network-opengym = {
      description = "Ensure the rootless openGym network exists";
      requires = [ userManager ];
      after = [ userManager "srv.mount" ];
      bindsTo = [ userManager "srv.mount" ];
      unitConfig.ConditionPathIsMountPoint = "/srv";
      environment = {
        HOME = containerUser.home;
        XDG_RUNTIME_DIR = "/run/user/${toString containerUser.uid}";
      };
      path = [ config.virtualisation.podman.package ];
      script = ''
        podman network exists opengym || podman network create --driver bridge opengym
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = "containers";
        Group = "containers";
      };
    };
    podman-opengym-web = {
      requires = [ networkUnit ];
      after = [ networkUnit ];
    };
    podman-opengym-api = {
      requires = [ networkUnit ];
      after = [ networkUnit ];
    };
  };
}
