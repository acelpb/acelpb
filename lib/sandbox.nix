# systemd sandboxing for our own services (the nixpkgs modules set their own). Not a NixOS
# module: modules import it and merge a set into serviceConfig, then add what the unit needs
# (address families, IPAddressAllow/Deny, ...). See systemd.exec(5); check a unit on the NAS with
# `systemd-analyze security <unit>`.
{
  # For an unprivileged service (DynamicUser or its own User). Read-only system, no devices, no
  # capabilities, no privileged system calls, its own user namespace.
  strict = {
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    PrivateUsers = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    ProtectProc = "invisible";
    ProcSubset = "pid";
    NoNewPrivileges = true;
    CapabilityBoundingSet = "";
    AmbientCapabilities = "";
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    RemoveIPC = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
      "~@resources"
    ];
    UMask = "0077";
  };

  # For a root service that has to act on the whole system (load ZFS keys, mount datasets,
  # start units). Only options that create no mount namespace (a `zfs mount` inside one would
  # be private to the service) and take no capability away.
  rootSystemWide = {
    NoNewPrivileges = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
    # No UMask: `zfs mount` may create missing mount points, which must stay readable.
  };
}
