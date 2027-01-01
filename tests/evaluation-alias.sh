#!/bin/bash
# Run on a fresh Darwin temporary directory and the synthetic three-position Mix fixture.
set -euo pipefail
b=$1 p=$2
[[ $p == /private/tmp/* || $p == /private/var/* ]]
[[ ! -e $p && -n $BOOMBOX_FIXTURE ]]
"$b" --capabilities | jq -e '.fixtures and .internal' >/dev/null
mkdir "$p" "$p"/{config,cache,work,takes}
export XDG_CONFIG_HOME=$p/config XDG_CACHE_HOME=$p/cache
aliasPath=${p#/private}
"$b" config profile Player mp3 - album ascending --format json >"$p/profile"
for k in config cache both dots;do
  d=$p/out-$k
  mkdir "$d"
  echo pdf >"$d/keep.pdf"
  "$b" write Mix --stage --format json >"$p/$k.stage"
  id=$(jq -er .prepared_id "$p/$k.stage")
  args=(--prepared "$id" --output "$d")
  "$b" write "${args[@]}" --dry-run --format json >"$p/$k.plan"
  (
    case $k in
      config) export XDG_CONFIG_HOME=$aliasPath/config;;
      cache) export XDG_CACHE_HOME=$aliasPath/cache;;
      both) export XDG_CONFIG_HOME=$aliasPath/config XDG_CACHE_HOME=$aliasPath/cache;;
      dots) export XDG_CONFIG_HOME=$p/./config/ XDG_CACHE_HOME=$p/./cache/;;
    esac
    "$b" write --prepared "$id" --output "$aliasPath/./out-$k/" --dry-run --format json >"$p/$k.query"
    token=$(jq -er .plan_id "$p/$k.plan")
    jq -e --arg t "$token" '.plan_id==$t' "$p/$k.query"
    bash "$(dirname "$0")/folder-client.sh" "$b" add "$p/$k.run" "${args[@]}" --plan-id "$token"
  )
  jq -e --arg id "$id" '.prepared_id==$id and .converted==0 and .verified==3 and .new_recording_count==0' "$p/$k.run/result"
  [[ $(cat "$d/keep.pdf") == pdf ]]
done

# Aliases do not authorize an arbitrary link or a cloned configuration.
"$b" write Mix --stage --format json >"$p/binding"
id=$(jq -er .prepared_id "$p/binding")
query(){ "$b" write --prepared "$id" --stage --dry-run --format json; }
ln -s "$p/config" "$p/link"
if XDG_CONFIG_HOME=$p/link query >"$p/link.json";then exit 1;fi
for k in config cache;do
  mv "$p/$k" "$p/$k.old"
  cp -R "$p/$k.old" "$p/$k"
  if query >"$p/$k.clone";then exit 1;fi
  mv "$p/$k" "$p/$k.copy"
  mv "$p/$k.old" "$p/$k"
  query |jq -e '.can_retry'
done
"$b" write --prepared "$id" --discard --format json >"$p/discard"
