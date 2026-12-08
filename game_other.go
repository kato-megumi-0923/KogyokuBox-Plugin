//go:build !windows

package main

import "errors"

func gameRunning() (bool, error) {
	return false, errors.New("该游戏数据插件仅支持 Windows")
}

func findGameExecutable() (string, error) {
	return "", errors.New("该游戏数据插件仅支持 Windows")
}
