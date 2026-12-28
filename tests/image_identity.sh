field() { /usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null; }
# Match the exact backing path and its entity. Do not trust a label or a reused disk number.
image_entity() {
    local image=$1 mount=$2 i=0 j path where node
    /usr/bin/hdiutil info -plist > "$work/images.plist" || return 1
    while path=$(field "$work/images.plist" "images.$i.image-path"); do
        if [[ $path == "$image" ]]; then
            j=0
            while node=$(field "$work/images.plist" "images.$i.system-entities.$j.dev-entry"); do
                where=$(field "$work/images.plist" "images.$i.system-entities.$j.mount-point") || where=
                if [[ $where == "$mount" ]]; then printf '%s\n' "$node"; return 0; fi
                j=$((j+1))
            done
        fi
        i=$((i+1))
    done
    return 1
}
verify_card() {
    local node
    node=$(image_entity "$card_image" "$card") || return 1
    [[ $node == /dev/disk* && ! -L $card ]] || return 1
    /usr/sbin/diskutil info -plist "$card" > "$work/card.plist" || return 1
    [[ $(field "$work/card.plist" DeviceNode) == "$node" &&
       $(field "$work/card.plist" BusProtocol) == 'Disk Image' &&
       $(field "$work/card.plist" MountPoint) == "$card" &&
       $(field "$work/card.plist" FilesystemType) == exfat &&
       $(field "$work/card.plist" VolumeName) == "$volume" ]]
}
