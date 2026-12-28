#!/bin/bash
# teslalivecam-patch.sh — root 侧兜底补丁脚本（bash + coreutils）
# 当原生 teslalivecam-patcher 无法 exec（trustcache 不可用等）时由 deb postinst 调用。
# 只处理 Tesla iOS 4.63.5 原版 main.jsbundle（130,755,079 B, md5 e57981...）。

SIZE=130755079
ORIG_MD5=e57981d142202c119183483525663411
PATCHED_MD5=4306efc42e047554a87ccfbd95469e93
BACKUP_SUFFIX=.teslalivecam.orig
TMP_SUFFIX=.teslalivecam.tmp

# dpkg postinst 的 PATH 不一定包含 rootless / roothide 的 coreutils 目录
for d in /var/jb/usr/bin /var/jb/bin /usr/bin /bin /rootfs/var/jb/usr/bin; do
    case ":$PATH:" in
        *":$d:"*) ;;
        *) [ -d "$d" ] && PATH="$PATH:$d" ;;
    esac
done
export PATH

for tool in md5sum sha1sum dd head wc tr cp mv; do
    command -v "$tool" >/dev/null 2>&1 || { echo "missing tool: $tool"; exit 0; }
done

patch_bundle() {
    local app="$1"
    local f="$app/main.jsbundle"
    [ -f "$f" ] || { echo "no main.jsbundle: $app"; return 0; }

    local sz
    sz=$(wc -c < "$f" | tr -d ' \t')
    if [ "$sz" != "$SIZE" ]; then
        echo "unsupported main.jsbundle size $sz: $f"
        return 0
    fi

    local md5
    md5=$(md5sum "$f")
    md5=${md5%% *}
    if [ "$md5" = "$PATCHED_MD5" ]; then
        echo "main.jsbundle already patched: $f"
        return 0
    fi
    if [ "$md5" != "$ORIG_MD5" ]; then
        echo "unsupported main.jsbundle md5=$md5: $f"
        return 0
    fi

    local bak="$f$BACKUP_SUFFIX"
    if [ ! -f "$bak" ]; then
        cp -p "$f" "$bak" 2>/dev/null || cp "$f" "$bak" || { echo "backup failed: $bak"; return 1; }
        echo "backup saved: $bak"
    fi

    local tmp="$f$TMP_SUFFIX"
    rm -f "$tmp"
    cp "$f" "$tmp" || { echo "create temp failed: $tmp"; return 1; }

    # 4 个门控函数整体替换为 78 00 5c 00 + 0x00 填充
    local spec off len
    for spec in "0x03B88A38 101" "0x03D78936 77" "0x0322073D 34" "0x041DA581 170"; do
        off=$(( ${spec%% *} ))
        len=${spec##* }
        dd if=/dev/zero of="$tmp" bs=1 seek="$off" count="$len" conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }
        printf '\x78\x00\x5c\x00' | dd of="$tmp" bs=1 seek="$off" conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }
    done

    # 5 处横幅行 JmpFalse -> Jmp + Unreachable
    printf '\x8e\x71\x00' | dd of="$tmp" bs=1 seek=$((0x03D2D581)) conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }
    printf '\x8e\x3c\x00' | dd of="$tmp" bs=1 seek=$((0x03D2DCB2)) conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }
    printf '\x8e\x24\x00' | dd of="$tmp" bs=1 seek=$((0x03D2DCF4)) conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }
    printf '\x8e\x29\x00' | dd of="$tmp" bs=1 seek=$((0x03D2DD1E)) conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }
    printf '\x8e\x24\x00' | dd of="$tmp" bs=1 seek=$((0x03D2DD4D)) conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }

    # 末尾 20 字节 = sha1(file[:-20])
    local hex
    hex=$(head -c $((SIZE - 20)) "$tmp" | sha1sum)
    hex=${hex%% *}
    if [ ${#hex} -ne 40 ]; then
        echo "sha1 failed"
        rm -f "$tmp"
        return 1
    fi
    local esc="" i byte
    for ((i = 0; i < 40; i += 2)); do
        byte=$((16#${hex:i:2}))
        esc+=$(printf '\\%03o' "$byte")
    done
    printf '%b' "$esc" | dd of="$tmp" bs=1 seek=$((SIZE - 20)) conv=notrunc 2>/dev/null || { rm -f "$tmp"; return 1; }

    local pmd5
    pmd5=$(md5sum "$tmp")
    pmd5=${pmd5%% *}
    if [ "$pmd5" != "$PATCHED_MD5" ]; then
        echo "patched md5 mismatch ($pmd5), keeping original"
        rm -f "$tmp"
        return 1
    fi

    chown mobile:mobile "$tmp" 2>/dev/null
    mv -f "$tmp" "$f" || { echo "rename failed: $f"; rm -f "$tmp"; return 1; }
    chmod 644 "$f" 2>/dev/null
    echo "main.jsbundle patched OK (md5=$pmd5): $f"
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
