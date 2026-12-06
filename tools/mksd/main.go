// Command mksd 把宿主目录打包成 MT6252 模拟器用的 SD 卡镜像（MBR + FAT32）。
//
// 相比原来的 create_sd_img.sh（dd + fdisk + mkfs.fat + 临时分区文件）：
//   - 纯 Go，无 root、无 fdisk/mkfs.fat、无外部工具
//   - 直接把一个文件夹变成卡里的内容
//   - 输出大小可配（默认 64M，旧脚本固定 512M）
//
// 用法：
//
//	mksd [-source Rom/sdcard] [-output Rom/fat32.img] [-size 64M] [-label SDCARD]
//
// 布局：扇区 0 是 MBR，第一个分区从 2048 扇区（1MB）开始、类型 0x0b（W95 FAT32），
// 和原 fdisk 脚本一致，固件按整盘字节偏移访问。
//
// 为什么用 go-diskfs：
//   - 它按 dosfstools 的标准表选簇大小（≤260MB 用 512B 簇），小卡也是合法 FAT32；
//     固件对 FAT32 的簇数下限（65525）有要求，4KB 簇的小卡会被判为挂载失败
//   - MBR 分区表是库的原生功能，分区类型可以写成 0x0b
package main

import (
	"flag"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	diskfs "github.com/diskfs/go-diskfs"
	"github.com/diskfs/go-diskfs/disk"
	"github.com/diskfs/go-diskfs/filesystem"
	"github.com/diskfs/go-diskfs/partition/mbr"
)

const (
	sectorSize   = 512
	partStartLBA = 2048 // 1MB 对齐，与原 fdisk 脚本一致
	partType     = 0x0b // W95 FAT32 (CHS)
)

func main() {
	root, err := findRepoRoot()
	if err != nil {
		root = "."
	}
	srcDefault := filepath.Join(root, "assets", "sdcard")
	outDefault := filepath.Join(root, "rom", "fat32.img")

	src := flag.String("source", srcDefault, "要写入 SD 卡的目录（默认 <项目根>/assets/sdcard）")
	out := flag.String("output", outDefault, "输出的整盘镜像（默认 <项目根>/rom/fat32.img）")
	sizeStr := flag.String("size", "64M", "整盘大小，如 64M / 512M / 1G")
	label := flag.String("label", "SDCARD", "FAT 卷标")
	flag.Parse()

	if err := run(*src, *out, *sizeStr, *label); err != nil {
		fmt.Fprintln(os.Stderr, "mksd:", err)
		os.Exit(1)
	}
}

func run(src, out, sizeStr, label string) error {
	total, err := parseSize(sizeStr)
	if err != nil {
		return err
	}

	partSectors := (total / sectorSize) - partStartLBA
	if partSectors <= 0 {
		return fmt.Errorf("镜像太小: %s", sizeStr)
	}

	// 源目录不存在时按空卡处理
	if err := os.MkdirAll(src, 0o755); err != nil {
		return fmt.Errorf("创建源目录 %s: %w", src, err)
	}

	_ = os.Remove(out)
	d, err := diskfs.Create(out, total, diskfs.SectorSize512)
	if err != nil {
		return fmt.Errorf("创建镜像 %s: %w", out, err)
	}

	// MBR 分区表：一个可引导的 FAT32 分区
	if err := d.Partition(&mbr.Table{
		LogicalSectorSize:  sectorSize,
		PhysicalSectorSize: sectorSize,
		Partitions: []*mbr.Partition{{
			Index:    1,
			Bootable: true,
			Type:     mbr.Type(partType),
			Start:    partStartLBA,
			Size:     uint32(partSectors),
		}},
	}); err != nil {
		return fmt.Errorf("写 MBR 失败: %w", err)
	}

	// FAT32 文件系统
	fsys, err := d.CreateFilesystem(disk.FilesystemSpec{
		Partition:   1,
		FSType:      filesystem.TypeFat32,
		VolumeLabel: label,
	})
	if err != nil {
		return fmt.Errorf("格式化 FAT32 失败: %w", err)
	}

	// 目录 → 卡
	if err := populate(fsys, src); err != nil {
		return err
	}
	if err := fsys.Close(); err != nil {
		return err
	}
	if err := d.Close(); err != nil {
		return err
	}

	fmt.Printf("==> 已生成 %s（整盘 %s，分区 %s，来源 %s）\n", out, sizeStr, human(int64(partSectors)*sectorSize), src)

	return nil
}

// populate 把宿主目录写进 FAT32 文件系统，跳过以 "." 开头的名字。
func populate(fsys filesystem.FileSystem, src string) error {
	return filepath.WalkDir(src, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		if rel == "." {
			return nil
		}
		if strings.HasPrefix(d.Name(), ".") {
			if d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}

		target := "/" + filepath.ToSlash(rel)
		if d.IsDir() {
			return fsys.Mkdir(target)
		}
		if !d.Type().IsRegular() {
			return nil
		}

		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		f, err := fsys.OpenFile(target, os.O_CREATE|os.O_RDWR)
		if err != nil {
			return fmt.Errorf("创建 %s: %w", target, err)
		}
		if _, err := f.Write(data); err != nil {
			f.Close()
			return fmt.Errorf("写入 %s: %w", target, err)
		}
		return f.Close()
	})
}

// findRepoRoot 从当前目录向上找 build.zig，定位项目根，
// 这样无论从仓库根还是 tools/mksd 里执行，默认路径都正确。
func findRepoRoot() (string, error) {
	dir, err := os.Getwd()
	if err != nil {
		return "", err
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, "build.zig")); err == nil {
			return dir, nil
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return "", fmt.Errorf("找不到项目根（build.zig）")
}

func parseSize(s string) (int64, error) {
	t := strings.ToUpper(strings.TrimSpace(s))
	mult := int64(1)
	switch {
	case strings.HasSuffix(t, "K"):
		mult = 1024
	case strings.HasSuffix(t, "M"):
		mult = 1024 * 1024
	case strings.HasSuffix(t, "G"):
		mult = 1024 * 1024 * 1024
	}
	if mult != 1 {
		t = t[:len(t)-1]
	}
	n, err := strconv.ParseInt(t, 10, 64)
	if err != nil {
		return 0, fmt.Errorf("无法解析大小 %q", s)
	}
	return n * mult, nil
}

func human(n int64) string {
	switch {
	case n >= 1024*1024*1024:
		return fmt.Sprintf("%.1fG", float64(n)/(1024*1024*1024))
	case n >= 1024*1024:
		return fmt.Sprintf("%.0fM", float64(n)/(1024*1024))
	default:
		return fmt.Sprintf("%dK", n/1024)
	}
}
