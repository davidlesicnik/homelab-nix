{ lib, pkgs, ... }:
{
  virtualisation.oci-containers.containers.folderframe = {
    imageManifest = ./Dockerfile;
    healthcheck.command = [
      "wget"
      "-q"
      "-T"
      "5"
      "-O"
      "/dev/null"
      "http://127.0.0.1:8080/"
    ];
    networks = [ "proxy" ];
    labels."dockhand.url" = "https://kiosk.lesicnik.eu";
    environment = import ./config.nix;
    entrypoint = "/bin/sh";
    cmd = [ "/run/kiosk-entrypoint.sh" ];
    volumes = [
      "folderframe-config:/config"
      "${./folderframe.config.json}:/config/folderframe.config.json:ro"
      "${./entrypoint.sh}:/run/kiosk-entrypoint.sh:ro"
      "/mnt/media/photos/iCloud-Kiosk/Display:/media/Kiosk:ro"
    ];
  };

  systemd.services.podman-folderframe = {
    requires = [ "mnt-media.mount" ];
    after = [ "mnt-media.mount" ];
    bindsTo = [ "mnt-media.mount" ];
    preStart = lib.mkBefore ''
      ${pkgs.util-linux}/bin/findmnt --noheadings --types nfs,nfs4 --mountpoint /mnt/media >/dev/null
      test -d /mnt/media/photos/iCloud-Kiosk/Display
    '';
    serviceConfig.Restart = lib.mkForce "always";
  };
}
