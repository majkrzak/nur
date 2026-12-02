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
              id = mkOption {
                type = nullOr str;
                default = null;
              };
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
                        search = mkOption {
                          type = str;
                          readOnly = true;
                          default = name;
                        };
                        aliases = mkOption {
                          type = listOf str;
                          default = [ ];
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
        ${concatMapStrings (bucket: ''
          buckets=$(garage json-api ListBuckets | jq -c .)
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
          buckets=$(garage json-api ListBuckets | jq -c .)
          keys=$(garage json-api ListKeysInfo | jq -c .)
          ${
            if key.id != null then
              ''
                key=$(jq -c --arg id ${escapeShellArg key.id} '.[] | select(.accessKeyId == $id)' <<<"$keys")
                if [[ -z $key ]]; then
                  echo "Key ${escapeShellArg key.id} does not exist and cannot be created."
                  exit 1
                fi
              ''
            else
              ''
                matches=$(jq -c --arg name ${escapeShellArg key.name} '[.[] | select(.name == $name)]' <<<"$keys")
                case $(jq 'length' <<<"$matches") in
                  0)
                    key=$(garage json-api CreateKey ${
                      escapeShellArg (toJSON {
                        name = key.name;
                      })
                    } | jq -c .)
                    ;;
                  1)
                    key=$(jq -c '.[0]' <<<"$matches")
                    ;;
                  *)
                    echo "Multiple keys with matching name ${escapeShellArg key.name}."
                    exit 1
                    ;;
                esac
              ''
          }
          ${concatMapStrings (bucket: ''
            bucket=$(garage json-api GetBucketInfo ${
              escapeShellArg (toJSON {
                search = bucket.search;
              })
            })
            if [[ -z $bucket ]]; then
              echo "Bucket ${escapeShellArg bucket.search} does not exist."
              exit 1
            fi
            jq -c --argjson key "$key" --argjson aliases ${escapeShellArg (toJSON bucket.aliases)} '.id as $id | ($aliases - ([$key.buckets[] | select(.id == $id) | (.localAliases // [])[]]))[] | {bucketId: $id, localAlias: ., accessKeyId: $key.accessKeyId}' <<<"$bucket" | while IFS= read -r payload; do
              garage json-api AddBucketAlias "$payload" >/dev/null
            done
            ${optionalString (bucket.read == true || bucket.write == true || bucket.owner == true) ''
              garage json-api AllowBucketKey "$(jq -cn --argjson key "$key" --argjson bucket "$bucket" --argjson permissions ${
                escapeShellArg (toJSON {
                  read = bucket.read == true;
                  write = bucket.write == true;
                  owner = bucket.owner == true;
                })
              } '{bucketId: $bucket.id, accessKeyId: $key.accessKeyId, permissions: $permissions}')" >/dev/null
            ''}
            ${optionalString (bucket.read == false || bucket.write == false || bucket.owner == false) ''
              garage json-api DenyBucketKey "$(jq -cn --argjson key "$key" --argjson bucket "$bucket" --argjson permissions ${
                escapeShellArg (toJSON {
                  read = bucket.read == false;
                  write = bucket.write == false;
                  owner = bucket.owner == false;
                })
              } '{bucketId: $bucket.id, accessKeyId: $key.accessKeyId, permissions: $permissions}')" >/dev/null
            ''}
          '') (attrValues key.buckets)}
        '') (attrValues cfg.ensureKeys)}
      '';
    };
  };
}
