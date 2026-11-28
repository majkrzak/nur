{
  lib,
  pkgs,
  config,
  ...
}:
let
  inherit (lib)
    mkOption
    attrValues
    concatMapStrings
    escapeShellArg
    mkIf
    optionalString
    toJSON
    ;
  inherit (lib.types)
    attrsOf
    listOf
    submodule
    str
    bool
    nullOr
    ;
  cfg = config.services.garage;
in
{
  options.services.garage = {
    ensureBuckets = mkOption {
      type = attrsOf (
        submodule (
          { name, ... }: {
            options = {
              id = mkOption {
                type = nullOr str;
                default = null;
              };
              aliases = mkOption {
                type = listOf str;
                default = [ name ];
              };
            };
          }
        )
      );
    };
    ensureKeys = mkOption {
      type = attrsOf (
        submodule (
          { name, ... }: {
            options = {
              name = mkOption {
                type = str;
                readOnly = true;
                default = name;
              };
              buckets = mkOption {
                type = attrsOf (
                  submodule (
                    { name, ... }: {
                      options = {
                        name = mkOption {
                          type = str;
                          readOnly = true;
                          default = name;
                        };
                        alias = mkOption {
                          type = nullOr str;
                          default = null;
                        };
                        read = mkOption {
                          type = nullOr bool;
                          default = null;
                        };
                        write = mkOption {
                          type = nullOr bool;
                          default = null;
                        };
                        owner = mkOption {
                          type = nullOr bool;
                          default = null;
                        };
                      };
                    }
                  )
                );
              };
            };
          }
        )
      );
    };
  };
  config = mkIf (cfg.enable && (cfg.ensureBuckets != { } || cfg.ensureKeys != { })) {
    systemd.services.garage-ensure = {
      wantedBy = [ "multi-user.target" ];
      requires = [ "garage.service" ];
      after = [ "garage.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      path = [
        cfg.package
        pkgs.jq
      ];
      script = ''
        garage json-api GetClusterHealth >/dev/null

        buckets=$(garage json-api ListBuckets | jq -c .)
        keys=$(garage json-api ListKeys | jq -c .)

        ${concatMapStrings (bucket: ''
          ${
            if bucket.id != null then
              ''
                bucket=$(jq -c --arg id ${escapeShellArg bucket.id} '.[] | select(.id == $id)' <<<"$buckets")
                if [[ -z $bucket ]]; then
                  echo "Bucket ${escapeShellArg bucket.id} does not exist and cannot be created."
                  exit 1
                fi
              ''
            else
              ''
                matches=$(jq -c --argjson aliases ${escapeShellArg (toJSON bucket.aliases)} '[.[] | select(any(.globalAliases[]; . as $x | $aliases | index($x) != null))]' <<<"$buckets")
                case $(jq 'length' <<<"$matches") in
                  0)
                    bucket=$(garage json-api CreateBucket | jq -c .)
                    ;;
                  1)
                    bucket=$(jq -c '.[0]' <<<"$matches")
                    ;;
                  *)
                    echo "Multiple buckets with matching aliases."
                    exit 1
                    ;;
                esac
              ''
          }
          jq -c --argjson aliases ${escapeShellArg (toJSON bucket.aliases)} '.id as $id | ($aliases - (.globalAliases // []))[] | {bucketId: $id, globalAlias: .}' <<<"$bucket" | while IFS= read -r payload; do
            garage json-api AddBucketAlias "$payload" >/dev/null
          done
        '') (attrValues cfg.ensureBuckets)}
        ${concatMapStrings (key: ''
          if ! garage key info ${escapeShellArg key.name} >/dev/null 2>&1; then
            garage key create ${escapeShellArg key.name} >/dev/null
          fi
          ${concatMapStrings (
            bucket:
            optionalString (bucket.alias != null) ''
              garage bucket alias ${escapeShellArg bucket.name} ${escapeShellArg bucket.alias} --local ${escapeShellArg key.name} >/dev/null
            ''
            + optionalString (bucket.read == true || bucket.write == true || bucket.owner == true) ''
              garage bucket allow ${
                optionalString (bucket.read == true) "--read"
                + optionalString (bucket.write == true) "--write"
                + optionalString (bucket.owner == true) "--owner"
              } ${escapeShellArg bucket.name} --key ${escapeShellArg key.name} >/dev/null
            ''
            + optionalString (bucket.read == false || bucket.write == false || bucket.owner == false) ''
              garage bucket deny ${
                optionalString (bucket.read == false) "--read"
                + optionalString (bucket.write == false) "--write"
                + optionalString (bucket.owner == false) "--owner"
              } ${escapeShellArg bucket.name} --key ${escapeShellArg key.name} >/dev/null
            ''
          ) (attrValues key.buckets)}
        '') (attrValues cfg.ensureKeys)}
      '';
    };
  };
}
