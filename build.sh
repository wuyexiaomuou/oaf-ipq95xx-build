#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# OAF 7.0 编译脚本 v5（apk 解包校验改走构建树 oaf.ko + 修正 .vermagic 语义）
# 目标：ImmortalWrt SNAPSHOT r0-8cfdd7f / 6.18.67 / qualcommbe-ipq95xx / apk
# 用法：bash build.sh            一键跑完 8 步
#       STOP=2 bash build.sh    只跑到第 2 步（配合"一步一截图"逐步确认）
# 需要：Ubuntu 22.04/24.04 或 WSL2、15~25 GB 空间、4 核以上、可访问 github.com
# 产物：$WORK/out/ 下四个 .apk
# ---------------------------------------------------------------------------
set -euo pipefail

COMMIT=8cfdd7fbf9c7d707152f40da328853c713bd357c   # = 固件 DISTRIB_REVISION r0-8cfdd7f
WORK=$(realpath -m "${WORK:-$HOME/oaf-build}")
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)   # 脚本所在绝对目录，供定位离线源码包（cd 后仍有效）
JOBS="${JOBS:-$(nproc)}"
OUT="$WORK/out"
SRC="$WORK/OpenAppFilter"
FEED=oaf
# 路由器 C1 实测值：modinfo /lib/modules/6.18.67/nf_conntrack.ko 的 vermagic
VERMAGIC_OK="6.18.67 SMP mod_unload aarch64"

log(){ echo; echo "===== $* ====="; }
step(){ local n=$1; if [ -n "${STOP:-}" ] && [ "$n" -gt "$STOP" ]; then
  echo; echo "STOP=$STOP：已停在第 $n 步之前。确认截图后执行 STOP=$((n)) bash build.sh 继续。"; exit 0; fi; }
die(){ echo; echo "!!! 错误：$*"; exit 1; }

step 0
log "0/8 环境检查"
mkdir -p "$WORK" "$OUT"
df -h "$WORK" || true
AVAIL=$(df -BG --output=avail "$WORK" 2>/dev/null | tail -1 | tr -dc 0-9)
[ "${AVAIL:-0}" -ge 15 ] || echo "警告：$WORK 可用空间不足 15 GB，建议先扩盘，否则可能中途失败"
echo "WORK=$WORK  JOBS=$JOBS  COMMIT=${COMMIT:0:7}"

step 1
log "1/8 安装构建依赖"
if command -v apt-get >/dev/null; then
  sudo apt-get update -qq
  # 核心包：Ubuntu 22.04 / 24.04 / GitHub runner 均存在，缺一即停
  sudo apt-get install -y -qq \
    build-essential clang flex bison g++ gawk gcc-multilib gettext \
    git libncurses-dev libssl-dev python3 rsync unzip zlib1g-dev \
    file wget zstd libelf-dev ccache
  # 版本相关/可选包：22.04 需要 python3-distutils，24.04 已移除该包；
  # 逐个尝试，缺失只提示不中断（prereq-build.mk 对 py>=3.12 不检查 distutils）
  for p in python3-distutils python3-setuptools swig libpython3-dev \
           libjson-perl libparse-yapp-perl ecj fastjar; do
    sudo apt-get install -y -qq "$p" >/dev/null 2>&1 || echo "  （可选，跳过：$p）"
  done
else
  echo "非 apt 系统，请自行按 include/prereq-build.mk 准备构建依赖"
fi

step 2
log "2/8 拉取 ImmortalWrt 源码并锁定到固件同版 commit"
cd "$WORK"
[ -d immortalwrt/.git ] || git clone --filter=blob:none https://github.com/immortalwrt/immortalwrt.git immortalwrt
cd immortalwrt
git cat-file -e "${COMMIT}^{commit}" 2>/dev/null || git fetch origin master --depth=200
git checkout -f "$COMMIT"
[ "$(git rev-parse HEAD)" = "$COMMIT" ] || die "commit 未锁定成功，当前 $(git rev-parse HEAD)"
echo "源码 commit : $(git rev-parse HEAD)"
echo "固件 revision: r0-8cfdd7f"
echo "--- 内核版本佐证（应为 6.18.67）---"
grep -E 'LINUX_VERSION-6.18|LINUX_KERNEL_HASH-6.18.67' target/linux/generic/kernel-6.18 || true

step 3
log "3/8 准备 OAF 源码并注册为 src-link 本地 feed"
cd "$WORK"
if [ ! -f "$SRC/oaf/Makefile" ]; then
  # 兼容三种放置方式：$WORK/build 内、脚本所在目录（本地 WSL）、GitHub 仓库根目录（Actions）
  TARBALL=""
  for c in "$WORK/OpenAppFilter-src.tar.gz" \
           "$SCRIPT_DIR/OpenAppFilter-src.tar.gz" \
           "${GITHUB_WORKSPACE:+$GITHUB_WORKSPACE/OpenAppFilter-src.tar.gz}"; do
    [ -n "$c" ] && [ -f "$c" ] && { TARBALL="$c"; break; }
  done
  if [ -n "$TARBALL" ]; then
    echo "使用离线源码包: $TARBALL"
    tar -xzf "$TARBALL" -C "$WORK"
  else
    echo "未找到离线源码包，回退 git clone（源码版本可能漂移）"
    git clone --depth 1 https://github.com/destan19/OpenAppFilter.git "$SRC"
  fi
fi
for d in oaf open-app-filter luci-app-oaf; do
  [ -f "$SRC/$d/Makefile" ] || die "缺少 $SRC/$d/Makefile，源码包不完整"
done
[ -f "$SRC/luci-app-oaf/po/zh_Hans/oaf.po" ] || die "缺少中文翻译文件"
echo "源码包校验通过：$SRC （oaf / open-app-filter / luci-app-oaf + zh_Hans.po）"
cd immortalwrt
# video feed 的 qt5base/Config.in 在该配置组合下会触发 Kconfig
# "recursive dependency detected!"，干扰 defconfig 的符号归一化；
# OAF 完全不依赖 video feed，编译期间直接停用（只注释该行，不动其他 feed）。
sed -i -E 's/^(src-git[[:space:]]+video[[:space:]])/# \1/' feeds.conf.default
echo "--- 已停用 video feed ---"; grep -n '^# *src-git *video' feeds.conf.default || true
grep -q "^src-link $FEED " feeds.conf.default || echo "src-link $FEED $SRC" >> feeds.conf.default
./scripts/feeds update -a
# ImmortalWrt 自带 packages feed 里也有名为 open-app-filter 的源包（老版 appfilter）。
# feeds install -a 按 feeds.conf 顺序安装，packages 在前会先占住这个源包名，
# 后面的 oaf feed 被 install_src() 的 $installed{$name} 判定为已安装而静默跳过，
# 于是 package/feeds/oaf/open-app-filter 不存在，编出来的会是老版服务包。
# 因此：先卸载同名源包 → 只装 oaf feed → 再全量装其余 feed。
./scripts/feeds uninstall open-app-filter >/dev/null 2>&1 || true
./scripts/feeds install -a -p "$FEED"
./scripts/feeds install -a
for d in oaf open-app-filter luci-app-oaf; do
  [ -f "package/feeds/$FEED/$d/Makefile" ] || die "feed 未装好：package/feeds/$FEED/$d/Makefile 不存在"
done
echo "--- feed symlink 指向（应全部指向 $SRC）---"
for d in oaf open-app-filter luci-app-oaf; do
  echo "$d -> $(readlink -f "package/feeds/$FEED/$d")"
done
echo "--- appfilter 版本（应为 7.0.x）---"
grep -E '^PKG_(NAME|VERSION):=' "package/feeds/$FEED/open-app-filter/Makefile" || true
echo "feed 安装校验通过：package/feeds/$FEED/{oaf,open-app-filter,luci-app-oaf}"

step 4
log "4/8 写入 .config 并校验符号"
cat > .config <<'EOF'
CONFIG_TARGET_qualcommbe=y
CONFIG_TARGET_qualcommbe_ipq95xx=y
CONFIG_TARGET_qualcommbe_ipq95xx_DEVICE_askey_sbe1v1k=y
CONFIG_USE_APK=y
CONFIG_PACKAGE_kmod-oaf=y
CONFIG_PACKAGE_appfilter=y
CONFIG_PACKAGE_luci-app-oaf=y
CONFIG_PACKAGE_luci-i18n-oaf-zh-cn=y
CONFIG_LUCI_LANG_zh_Hans=y
CONFIG_PACKAGE_luci-compat=y
CONFIG_PACKAGE_luci-lua-runtime=y
CONFIG_PACKAGE_luci-lib-jsonc=y
EOF
make defconfig
for s in CONFIG_TARGET_qualcommbe_ipq95xx CONFIG_USE_APK \
         CONFIG_PACKAGE_kmod-oaf CONFIG_PACKAGE_appfilter \
         CONFIG_PACKAGE_luci-app-oaf; do
  grep -q "^$s=y" .config || die "符号 $s 未被 defconfig 接受，先检查 feed 与 luci.mk 是否齐全"
done
echo "--- defconfig 后中文包 / 语言符号 ---"
grep -E '^CONFIG_(LUCI_LANG_zh_Hans|PACKAGE_luci-i18n-oaf-zh-cn)=' .config || echo "(defconfig 未写回)"
# luci.mk 把翻译包定义为 HIDDEN 包：
#   DEFAULT:=LUCI_LANG_zh_Hans||(ALL&&m), DEPENDS:=$(PKG_NAME)
# 某些配置组合下 defconfig 不会把这个符号写回 .config（v3 正是在这里 die）。
# 双保险：① CONFIG_LUCI_LANG_zh_Hans=y 让 default 表达式自动选中它；
#         ② 若仍未写回，确认 metadata 有该符号后直接补写 .config。
grep -q 'config PACKAGE_luci-i18n-oaf-zh-cn' tmp/.config-package.in || \
  die "metadata 未生成 luci-i18n-oaf-zh-cn 符号：检查 po/zh_Hans 与 feeds/luci/luci.mk"
if ! grep -qE '^CONFIG_PACKAGE_luci-i18n-oaf-zh-cn=[ym]$' .config; then
  echo "CONFIG_PACKAGE_luci-i18n-oaf-zh-cn=y" >> .config
  echo "提示：defconfig 未保留中文包符号，已直接写入 .config（luci.mk 的 LUCI_BUILD_PACKAGES 会编译它）"
fi
echo "--- 生效的关键配置 ---"
grep -E '^CONFIG_(TARGET_qualcommbe|USE_APK|LUCI_LANG_zh_Hans|PACKAGE_(kmod-oaf|appfilter|luci-app-oaf|luci-i18n-oaf-zh-cn))' .config
# LuCI 界面包的 LUCI_DEPENDS 硬依赖，编译时会由依赖链自动选中；这里只做提示
for s in CONFIG_PACKAGE_luci-compat CONFIG_PACKAGE_luci-lua-runtime CONFIG_PACKAGE_luci-lib-jsonc; do
  grep -q "^$s=y" .config || echo "提示：$s 未直接选中（应由 luci-app-oaf 依赖链自动拉起）"
done

step 5
log "5/8 编译工具链"
make -j"$JOBS" toolchain/install V=s

step 6
log "6/8 编译内核（kmod 的 vermagic 由这里决定，最耗时）"
make -j"$JOBS" target/linux/compile V=s
# 直接定位 target 内核树（不要 -name 'linux-6.18*' 全盘找，会先命中 toolchain 的同名目录）
LINUXDIR=$(find build_dir -mindepth 2 -maxdepth 6 -type f -name '.vermagic' \
           -path '*linux-qualcommbe_ipq95xx*' -printf '%h\n' -quit)
[ -n "$LINUXDIR" ] || LINUXDIR=$(find build_dir -mindepth 2 -maxdepth 5 \
           -type d -name 'linux-6.18*' -path '*linux-qualcommbe_ipq95xx*' -print -quit)
echo "构建树内核目录: ${LINUXDIR:-未找到}"
if [ -n "${LINUXDIR:-}" ]; then
  # 注意：OpenWrt 的 .vermagic 文件存的是内核配置的 md5（kmod ABI hash），
  # 不是 "6.18.67 SMP mod_unload aarch64" 这种字符串，不能拿来 grep 比对。
  echo "--- 构建树 .vermagic（配置 md5，仅供诊断）---"
  cat "$LINUXDIR/.vermagic" 2>/dev/null || echo "(无 .vermagic 文件)"
  echo "--- UTS_RELEASE ---"; grep UTS_RELEASE "$LINUXDIR/include/generated/utsrelease.h" 2>/dev/null || true
  echo "--- 关键内核配置 ---"
  grep -E '^CONFIG_(SMP|MODULES|MODVERSIONS|MODULE_UNLOAD|LOCALVERSION|NF_CONNTRACK)=' "$LINUXDIR/.config" 2>/dev/null || true
fi
UTS=$(grep UTS_RELEASE "$LINUXDIR/include/generated/utsrelease.h" 2>/dev/null || true)
if [ -n "$UTS" ]; then
  echo "$UTS" | grep -q '"6.18.67"' || die "内核版本不是 6.18.67，已停止"
  echo "内核版本确认 6.18.67；真正的 vermagic 硬校验由第 8 步 oaf.ko 完成"
else
  echo "提示：未读到 UTS_RELEASE，改由第 8 步 oaf.ko 的 vermagic 硬校验兜底"
fi

step 7
log "7/8 编译四个包"
# 先编内核模块包，提供 kmod-nf-conntrack / kmod-nf-reject 依赖
make -j"$JOBS" package/kernel/linux/compile V=s
for p in oaf open-app-filter luci-app-oaf; do
  echo "--- make package/feeds/$FEED/$p/compile"
  make -j"$JOBS" "package/feeds/$FEED/$p/compile" V=s
done
# luci-i18n-oaf-zh-cn 由 luci.mk 从 po/zh_Hans/oaf.po 生成，跟随 luci-app-oaf 编译

step 8
log "8/8 收集产物并强制校验"
collect(){
  find bin -type f \( -name 'kmod-oaf*.apk' -o -name 'appfilter*.apk' \
       -o -name 'luci-app-oaf*.apk' -o -name 'luci-i18n-oaf-zh-cn*.apk' \) \
       -exec cp -v {} "$OUT/" \;
}
collect
missing=""
for pat in 'kmod-oaf*.apk' 'appfilter*.apk' 'luci-app-oaf*.apk' 'luci-i18n-oaf-zh-cn*.apk'; do
  # shellcheck disable=SC2086
  ls "$OUT"/$pat >/dev/null 2>&1 || missing="$missing $pat"
done
if [ -n "$missing" ]; then
  echo "缺少产物:$missing —— 回退执行全量编译 make -j$JOBS V=s（会较久）"
  make -j"$JOBS" V=s
  collect
fi
missing=""
for pat in 'kmod-oaf*.apk' 'appfilter*.apk' 'luci-app-oaf*.apk' 'luci-i18n-oaf-zh-cn*.apk'; do
  ls "$OUT"/$pat >/dev/null 2>&1 || missing="$missing $pat"
done
[ -z "$missing" ] || die "整编后仍缺:$missing —— 把 build.log 截图发我定位"

echo; echo "===== 产物清单（应为 4 个 .apk）====="; ls -lh "$OUT"
echo; echo "===== 校验 kmod-oaf 内容 ====="
# v4 在 GitHub runner 上用 GNU tar 直接解 .apk 报「无法解包」——apk-tools 的
# .apk 是多段压缩归档，tar -xf 在部分组合下会返回非 0。其实四个包已正常产出，
# 这道校验只是"假失败"。v5 改为：
#   ① 主校验直接读构建树里编出的 oaf.ko（kmod-oaf 包内就是它的 strip 版，vermagic 相同）
#   ② apk 解包降级为尽力而为的交叉验证，解不开只提示，不再误杀整个编译
KO=$(find build_dir -type f -name 'oaf.ko' -print -quit)
echo "构建树 oaf.ko: ${KO:-未找到}"
if [ -z "$KO" ]; then
  TMP=$(mktemp -d)
  for f in "$OUT"/kmod-oaf*.apk; do
    echo "--- 尝试解包 $f"
    tar -xf "$f" -C "$TMP" --ignore-zeros 2>/dev/null || \
      { gzip -dc "$f" 2>/dev/null | tar -xf - -C "$TMP" --ignore-zeros 2>/dev/null || true; }
    while IFS= read -r inner; do
      case "$inner" in
        *.tar.gz) tar -xzf "$inner" -C "$TMP" 2>/dev/null || true ;;
        *.tar.zst) zstd -dc "$inner" 2>/dev/null | tar -xf - -C "$TMP" 2>/dev/null || true ;;
      esac
    done < <(find "$TMP" -type f \( -name '*.tar.gz' -o -name '*.tar.zst' \) -print)
  done
  KO=$(find "$TMP" -type f -name 'oaf.ko' -print -quit)
  echo "解包得到 oaf.ko: ${KO:-未找到（仅提示，不阻断）}"
fi
[ -n "$KO" ] || die "构建树与 apk 包内均未找到 oaf.ko，产物可疑，把 build.log 发我定位"
echo "内核模块路径: $KO"
strings "$KO" > "$WORK/oaf_strings.txt" 2>/dev/null || true
VM=$(grep -m1 '^vermagic=' "$WORK/oaf_strings.txt" || true)
echo "模块 vermagic: ${VM:-(未读出)}"
echo "期望值      : vermagic=$VERMAGIC_OK"
[ "$VM" = "vermagic=$VERMAGIC_OK" ] || \
  die "oaf.ko 的 vermagic 与路由器不一致（$VM）——禁止安装，把 build.log 截图发我"
echo "✔ oaf.ko vermagic 硬校验通过：$VERMAGIC_OK"
echo
echo "完成。把 out/ 里的 .apk 上传到路由器 /tmp/oaf，再按一步一截图流程安装。"
