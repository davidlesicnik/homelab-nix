{
  config,
  pkgs,
  ...
}:
let
  containerUser = config.users.users.containers;
  userManager = "user@${toString containerUser.uid}.service";
  networkUnit = "podman-network-opengym.service";
  publicOrigin = "https://gym.lesicnik.eu";
  resolverSetup = pkgs.writeShellScript "opengym-podman-resolver.envsh" ''
    # Nginx resolves the API and MCP upstreams using Podman's network DNS.
    RESOLVER="$(awk '$1 == "nameserver" { print $2; exit }' /etc/resolv.conf)"
    test -n "$RESOLVER"
    export RESOLVER
  '';
in
{
  sops.secrets."opengym/oidc_client_secret" = {
    sopsFile = ./secrets.yaml;
    key = "oidc_client_secret";
  };
  sops.templates."opengym-api.env" = {
    content = ''
      OIDC_CLIENT_SECRET=${config.sops.placeholder."opengym/oidc_client_secret"}
    '';
    owner = "containers";
    group = "containers";
    mode = "0400";
    restartUnits = [ "podman-opengym-api.service" ];
  };

  virtualisation.oci-containers.containers = {
    opengym-web = {
      imageManifest = ./Dockerfile;
      networks = [ "proxy" "opengym" ];
      environment = {
        BACKEND = "opengym-api";
        MCP_BACKEND = "opengym-mcp";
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
        ORIGIN = publicOrigin;
        MCP = "on";
        DATA_DIR = "/data";
        TRUST_PROXY = "1";
        INVITE_ONLY = "1";
        FIRST_USER_ADMIN = "1";
        ALLOW_GUEST = "0";
        OIDC_ISSUER = "https://login.lesicnik.eu";
        OIDC_CLIENT_ID = "opengym";
        OIDC_LABEL = "Authelia";
        OIDC_SCOPES = "openid profile email groups";
        OIDC_ALLOWED_GROUPS = "admins";
      };
      environmentFiles = [ config.sops.templates."opengym-api.env".path ];
      volumes = [ "opengym-data:/data" ];
      healthcheck.command = [
        "wget"
        "-q"
        "-O"
        "/dev/null"
        "http://127.0.0.1:3000/api/health"
      ];
    };

    # Nix declares the sidecar directly, equivalent to Compose's mcp profile.
    opengym-mcp = {
      imageManifest = ./mcp.Dockerfile;
      networks = [ "opengym" ];
      environment = {
        OPENGYM_API_URL = "http://opengym-api:3000";
        ORIGIN = publicOrigin;
      };
      healthcheck.command = [
        "wget"
        "--spider"
        "-q"
        "http://127.0.0.1:3100/mcp/health"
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
      # Keep the web container up when Restic stops the API for a cold copy.
      wants = [
        "podman-opengym-api.service"
        "podman-opengym-mcp.service"
      ];
      after = [ networkUnit "podman-opengym-api.service" ];
    };
    podman-opengym-mcp = {
      requires = [ networkUnit ];
      wants = [ "podman-opengym-api.service" ];
      after = [ networkUnit "podman-opengym-api.service" ];
    };
    podman-opengym-api = {
      requires = [ networkUnit "sops-install-secrets.service" ];
      after = [ networkUnit "sops-install-secrets.service" ];
    };
  };
}
