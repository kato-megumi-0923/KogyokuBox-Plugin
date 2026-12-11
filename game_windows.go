package main

import (
	"errors"
	"fmt"
	"strings"
	"syscall"
	"unsafe"
)

func gameRunning() (bool, error) {
	_, err := findGameExecutable()
	if errors.Is(err, errGameNotRunning) {
		return false, nil
	}
	return err == nil, err
}

var errGameNotRunning = errors.New("未检测到运行中的《蓝色星原：旅谣》")

var queryFullProcessImageName = syscall.NewLazyDLL("kernel32.dll").NewProc("QueryFullProcessImageNameW")

// findGameExecutable 返回正在运行的游戏主程序完整路径，供小玉自动填游戏目录。
func findGameExecutable() (string, error) {
	snapshot, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return "", fmt.Errorf("无法检查游戏是否运行：%w", err)
	}
	defer syscall.CloseHandle(snapshot)

	var process syscall.ProcessEntry32
	process.Size = uint32(unsafe.Sizeof(process))
	for err = syscall.Process32First(snapshot, &process); err == nil; err = syscall.Process32Next(snapshot, &process) {
		name := syscall.UTF16ToString(process.ExeFile[:])
		if !strings.EqualFold(name, "AzurPromilia.exe") && !strings.EqualFold(name, gameExecutableJP) {
			continue
		}
		if path := processImagePath(process.ProcessID); path != "" {
			return path, nil
		}
	}
	if !errors.Is(err, syscall.ERROR_NO_MORE_FILES) {
		return "", fmt.Errorf("无法检查游戏是否运行：%w", err)
	}
	return "", errGameNotRunning
}

func processImagePath(pid uint32) string {
	const processQueryLimitedInformation = 0x1000
	handle, err := syscall.OpenProcess(processQueryLimitedInformation, false, pid)
	if err != nil {
		return ""
	}
	defer syscall.CloseHandle(handle)
	buffer := make([]uint16, 1024)
	size := uint32(len(buffer))
	result, _, _ := queryFullProcessImageName.Call(uintptr(handle), 0, uintptr(unsafe.Pointer(&buffer[0])), uintptr(unsafe.Pointer(&size)))
	if result == 0 || size == 0 || size > uint32(len(buffer)) {
		return ""
	}
	return syscall.UTF16ToString(buffer[:size])
}
