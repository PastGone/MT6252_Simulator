#!/bin/bash
# 创建 512MB SD 卡镜像文件 (FAT32 + MBR)
# 用法: ./create_sd_img.sh [输出路径]
# 默认输出到 Rom/fat32.img
# 无需 root 权限

set -e

OUTPUT="${1:-bin/Rom/fat32.img}"
OUTPUT_DIR="$(dirname "$OUTPUT")"

# 确保输出目录存在
mkdir -p "$OUTPUT_DIR"

echo "==> 创建 512MB 空白镜像: $OUTPUT"
dd if=/dev/zero of="$OUTPUT" bs=1M count=512 status=progress

echo "==> 创建 MBR 分区表 + FAT32 分区"
LANG=C fdisk "$OUTPUT" <<EOF
o
n
p
1
2048

t
b
a
w
EOF

echo "==> 格式化 FAT32 分区"
SECTOR_SIZE=512
PART_START=2048
OFFSET=$((PART_START * SECTOR_SIZE))
PART_SIZE=$((512 * 1024 * 1024 - OFFSET))

# 从镜像中提取分区数据到临时文件
TMP_FILE=$(mktemp /tmp/fat32_part.XXXXXX)
echo "   提取分区到临时文件 ..."
dd if="$OUTPUT" of="$TMP_FILE" bs="$SECTOR_SIZE" skip="$PART_START" count="$((PART_SIZE / SECTOR_SIZE))" status=progress 2>/dev/null

# 格式化临时文件
echo "   格式化 FAT32 ..."
mkfs.fat -F32 "$TMP_FILE" >/dev/null 2>&1

# 写回镜像
echo "   写回镜像 ..."
dd if="$TMP_FILE" of="$OUTPUT" bs="$SECTOR_SIZE" seek="$PART_START" status=progress 2>/dev/null

# 清理临时文件
rm -f "$TMP_FILE"

echo "==> 完成! 镜像已创建: $OUTPUT"
echo "   大小: $(du -h "$OUTPUT" | cut -f1)"
echo ""
echo "现在运行: xmake run"