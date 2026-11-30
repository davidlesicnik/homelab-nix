{ config, lib, ... }:
let
  secretNames = [
    "reset_password_jwt_secret_json"
    "session_secret_json"
    "storage_encryption_key_json"
    "oidc_hmac_secret_json"
    "oidc_signing_key_0_json"
    "oidc_client_bootstrap_client_json"
    "oidc_client_lubelogger_json"
    "oidc_client_home_assistant_json"
    "oidc_client_jellyfin_json"
    "oidc_client_opengym_json"
    "oidc_client_proxmox_ve_json"
    "oidc_client_proxmox_backup_server_json"
    "oidc_client_beszel_json"
    "oidc_client_tududi_json"
  ];
  placeholder = name: config.sops.placeholder."authelia/${name}";
  settings = import ./config.nix { secret = placeholder; };
  # Each encrypted setting is a JSON value, including its quotes. Substitute
  # outside JSON strings so multiline PEM keys and special characters survive.
  configuration = builtins.replaceStrings
    (map (name: builtins.toJSON (placeholder name)) secretNames)
    (map placeholder secretNames)
    (builtins.toJSON settings);
in
{
  # Keep authentication available during nightly backups. MFA/OIDC state is
  # snapshotted with SQLite's online backup API instead of stopping Authelia.
  homelab.podmanBackup.onlineSqlite."/srv/authelia/data" = "db.sqlite3";

  # A local socket limits access to the container user without a TCP listener.
  # Session state persists independently of the Authelia container and backups.
  services.redis.servers.authelia = {
    enable = true;
    port = 0;
    group = "containers";
    unixSocket = "/run/redis-authelia/redis.sock";
    unixSocketPerm = 660;
    appendOnly = true;
    appendFsync = "everysec";
    save = [ ];
    settings.maxmemory-policy = "noeviction";
  };

  systemd.services.redis-authelia.serviceConfig = {
    # Keep the directory inode mounted into Authelia across Redis restarts.
    RuntimeDirectoryPreserve = "yes";
    Restart = "on-failure";
    RestartSec = "2s";
  };

  sops.secrets = lib.genAttrs (map (name: "authelia/${name}") (secretNames ++ [ "users_database" ])) (name: {
    sopsFile = ./secrets.yaml;
    key = lib.removePrefix "authelia/" name;
  }) // {
    "authelia/users_database" = {
      sopsFile = ./secrets.yaml;
      key = "users_database";
      owner = "containers";
      group = "containers";
      mode = "0400";
      restartUnits = [ "podman-authelia.service" ];
    };
  };

  sops.templates."authelia-configuration.yml" = {
    # JSON is valid YAML and avoids indentation-sensitive secret substitution.
    content = configuration;
    owner = "containers";
    group = "containers";
    mode = "0400";
    restartUnits = [ "podman-authelia.service" ];
  };

  virtualisation.oci-containers.containers.authelia = {
    imageManifest = ./Dockerfile;
    healthcheck.command = [
      "wget"
      "-q"
      "-T"
      "5"
      "-O"
      "/dev/null"
      "http://127.0.0.1:9091/api/health"
    ];
    networks = [ "proxy" ];
    volumes = [
      "${config.sops.templates."authelia-configuration.yml".path}:/config/configuration.yml:ro"
      "${config.sops.secrets."authelia/users_database".path}:/config/users_database.yml:ro"
      "/run/redis-authelia:/run/redis-authelia:ro"
      "/srv/authelia/data:/data"
    ];
    labels."dockhand.url" = "https://login.lesicnik.eu";
  };

  systemd.services.podman-authelia = {
    requires = [ "sops-install-secrets.service" ];
    # Wants starts Redis first without stopping Authelia when Redis restarts;
    # its Redis client reconnects to the socket in the preserved directory.
    wants = [ "redis-authelia.service" ];
    after = [ "sops-install-secrets.service" "redis-authelia.service" ];
    restartTriggers = [ config.sops.templates."authelia-configuration.yml".file ];
    # Never initialize a fresh identity store instead of the migrated database.
    unitConfig.ConditionPathExists = "/srv/authelia/.migration-complete";
    serviceConfig.Restart = lib.mkForce "always";
  };
}
