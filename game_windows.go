package main

import (
	"errors"
	"fmt"
	"strings"
	"syscall"
	"unsafe"
)

func gameRunning() (bool, error) {
	snapshot, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return false, fmt.Errorf("无法检查游戏是否运行：%w", err)
	}
	defer syscall.CloseHandle(snapshot)

	var process syscall.ProcessEntry32
	process.Size = uint32(unsafe.Sizeof(process))
	for err = syscall.Process32First(snapshot, &process); err == nil; err = syscall.Process32Next(snapshot, &process) {
		if strings.EqualFold(syscall.UTF16ToString(process.ExeFile[:]), "AzurPromilia.exe") {
			return true, nil
		}
	}
	if !errors.Is(err, syscall.ERROR_NO_MORE_FILES) {
		return false, fmt.Errorf("无法检查游戏是否运行：%w", err)
	}
	return false, nil
}
