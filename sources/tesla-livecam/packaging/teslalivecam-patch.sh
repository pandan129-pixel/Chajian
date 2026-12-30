#!/bin/bash
# teslalivecam-patch.sh — root 侧兜底补丁脚本（bash + coreutils）
# 当原生 teslalivecam-patcher 无法 exec（trustcache 不可用等）时由 deb postinst 调用。
# 支持：Tesla iOS 4.63.5 (130755079 B) 与 4.64.1 (147321515 B)。

# dpkg postinst 的 PATH 不一定包含 rootless / roothide 的 coreutils 目录
for d in /var/jb/usr/bin /var/jb/bin /usr/bin /bin /rootfs/var/jb/usr/bin; do
    case ":$PATH:" in
        *":$d:"*) ;;
        *) [ -d "$d" ] && PATH="$PATH:$d" ;;
    esac
done
export PATH

BACKUP_SUFFIX=.teslalivecam.orig
TMP_SUFFIX=.teslalivecam.tmp

for tool in md5sum sha1sum dd head wc tr cp mv; do
    command -v "$tool" >/dev/null 2>&1 || { echo "missing tool: $tool"; exit 0; }
done

# "92ab18" -> 原始字节（经八进制转义，兼容 bash 3/5 的 printf %b）
write_hex() {
    local hex="$1" esc="" i byte
    for ((i = 0; i < ${#hex}; i += 2)); do
        byte=$((16#${hex:i:2}))
        esc+=$(printf '\\%03o' "$byte")
    done
    printf '%b' "$esc"
}

patch_bundle() {
    local app="$1"
    local f="$app/main.jsbundle"
    [ -f "$f" ] || { echo "no main.jsbundle: $app"; return 0; }

    local sz
    sz=$(wc -c < "$f" | tr -d ' \t')

    local orig patched legacy prev spec off len i
    local -a funcs jmp_off jmp_new
    case "$sz" in
        130755079)
            orig=e57981d142202c119183483525663411
            patched=4306efc42e047554a87ccfbd95469e93
            legacy=""
            prev=""
            funcs=("0x03B88A38 101" "0x03D78936 77" "0x0322073D 34" "0x041DA581 170")
            jmp_off=("0x03D2D581" "0x03D2DCB2" "0x03D2DCF4" "0x03D2DD1E" "0x03D2DD4D")
            jmp_new=("8e7100" "8e3c00" "8e2400" "8e2900" "8e2400")
            ;;
        147321515)
            # 1.0.5 哨兵门控：3 函数替换 + 5 横幅跳转 + shouldShowVehicleCameraRow 内 3 处小补丁
            # （绕过 interior/selfie、canUseCamera、phoneKeyAuthorized，只保留 sentry || dogMode）
            orig=d464fc0af01e259dd2db337d4087f4f5
            patched=de85f2c4c2e15f2379e985dfb90dc629
            legacy=1fa89dcdaba9ae7a9a5314240e841cbd   # 1.0.2 全解锁包，需从 .orig 备份重打
            prev=7a6ddc783db892ed57c31a253f487d12     # 1.0.4 入口门控包，可直接叠加 3 处小补丁
            funcs=("0x045BB97D 101" "0x03C4442B 34" "0x04DBAA08 213")
            jmp_off=("0x047A4A36" "0x047A5185" "0x047A51C7" "0x047A51F1" "0x047A5220" \
                     "0x047EF5C2" "0x047EF5D8" "0x047EF5E1")
            jmp_new=("8e7100" "8e3c00" "8e2400" "8e2900" "8e2400" \
                     "8e1000" "900300" "900300")
            ;;
        *)
            echo "unsupported main.jsbundle size $sz: $f"
            return 0
            ;;
    esac

    local md5 srcf="$f" inplace=0
    md5=$(md5sum "$f")
    md5=${md5%% *}
    if [ "$md5" = "$patched" ]; then
        echo "main.jsbundle already patched: $f"
        return 0
    fi

    local bak="$f$BACKUP_SUFFIX"
    if [ -n "$legacy" ] && [ "$md5" = "$legacy" ]; then
        local bmd5
        bmd5=$([ -f "$bak" ] && md5sum "$bak")
        bmd5=${bmd5%% *}
        if [ "$bmd5" != "$orig" ]; then
            echo "legacy patched bundle detected but original backup missing/invalid ($bak); skip $f"
            return 0
        fi
        echo "legacy 1.0.2 patched bundle detected, re-patching from original backup: $f"
        srcf="$bak"
    elif [ -n "$prev" ] && [ "$md5" = "$prev" ]; then
        echo "previous gated bundle detected, applying incremental patches in place: $f"
        inplace=1
    elif [ "$md5" != "$orig" ]; then
        echo "main.jsbundle md5 mismatch (size $sz): $md5 -> skip $f"
        return 0
    fi

    if [ ! -f "$bak" ]; then
        if [ "$inplace" = 1 ]; then
            echo "warning: original backup missing ($bak) during in-place upgrade"
        else
            cp -p "$f" "$bak" 2>/dev/null || cp "$f" "$bak" || { echo "backup failed: $bak"; return 1; }
            echo "backup saved: $bak"
        fi
    fi

    local tmp="$f$TMP_SUFFIX"
    rm -f "$tmp"
    cp "$srcf" "$tmp" || { echo "create temp failed: $tmp"; return 1; }

    # 4 个门控函数整体替换为 78 00 5c 00 + 0x00 填充
    for spec in "${funcs[@]}"; do
        off=$(( ${spec%% *} ))
        len=${spec##* }
        dd if=/dev/zero of="$tmp" bs=1 seek="$off" count="$len" conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }
        printf '\x78\x00\x5c\x00' | dd of="$tmp" bs=1 seek="$off" conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }
    done

    # 5 处横幅行 JmpFalse -> Jmp + Unreachable
    for i in "${!jmp_off[@]}"; do
        off=$(( jmp_off[i] ))
        write_hex "${jmp_new[i]}" | dd of="$tmp" bs=1 seek="$off" conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }
    done

    # 末尾 20 字节 = sha1(file[:-20])
    local hex esc=""
    hex=$(head -c $((sz - 20)) "$tmp" | sha1sum)
    hex=${hex%% *}
    if [ ${#hex} -ne 40 ]; then
        echo "sha1 failed"
        rm -f "$tmp"
        return 1
    fi
    local i byte
    for ((i = 0; i < 40; i += 2)); do
        byte=$((16#${hex:i:2}))
        esc+=$(printf '\\%03o' "$byte")
    done
    printf '%b' "$esc" | dd of="$tmp" bs=1 seek=$((sz - 20)) conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }

    local pmd5
    pmd5=$(md5sum "$tmp")
    pmd5=${pmd5%% *}
    if [ "$pmd5" != "$patched" ]; then
        echo "patched md5 mismatch ($pmd5), keeping original"
        rm -f "$tmp"
        return 1
    fi

    chown mobile:mobile "$tmp" 2>/dev/null
    mv -f "$tmp" "$f" || { echo "rename failed: $f"; rm -f "$tmp"; return 1; }
    chmod 644 "$f" 2>/dev/null
    echo "main.jsbundle patched OK (size $sz, md5=$pmd5): $f"
    return 0
}

found=0
# 同时尝试宿主路径与 roothide/vroot 下的 /rootfs 真实路径；两边命中同一文件时
# 第二次会因 md5 已是补丁版而直接跳过。
for info in /var/containers/Bundle/Application/*/Tesla*.app/Info.plist \
            /rootfs/var/containers/Bundle/Application/*/Tesla*.app/Info.plist; do
    [ -f "$info" ] || continue
    app="${info%/Info.plist}"
    [ -f "$app/main.jsbundle" ] || continue
    found=1
    echo "found Tesla app: $app"
    patch_bundle "$app"
done

if [ "$found" = 0 ]; then
    echo "no installed Tesla app (Tesla*.app) found under /var/containers/Bundle/Application"
fi
exit 0
