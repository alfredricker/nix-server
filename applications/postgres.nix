# The host's PostgreSQL, shared by every application on it that needs one.
#
# An application turns it on with `services.postgresql.enable = true`, declares its
# own database and roles (ensureDatabases / ensureUsers merge across modules) and
# adds its access rules to `cluster.postgres.hba`. Those rules replace NixOS's
# default pg_hba, which allows peer for every local user and md5 on loopback.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.postgresql;
in
{
  options.cluster.postgres.hba = lib.mkOption {
    type        = lib.types.lines;
    default     = "";
    description = ''
      pg_hba.conf lines contributed by applications, placed after the postgres
      superuser's peer line. Keep each rule scoped to the application's database.
    '';
  };

  config = lib.mkIf cfg.enable {
    services.postgresql = {
      package = pkgs.postgresql_16;
      # Applications reach it from the tailnet (100.64.0.0/10); pg_hba decides who.
      settings.listen_addresses = lib.mkForce "*";
      authentication = lib.mkOverride 10 ''
        # TYPE  DATABASE    USER        ADDRESS           METHOD
        local   all         postgres                      peer
        ${config.cluster.postgres.hba}'';
    };
  };
}
