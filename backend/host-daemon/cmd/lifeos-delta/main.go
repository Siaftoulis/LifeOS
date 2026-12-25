package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"

	"lifeos/host-daemon/internal/delta"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	switch os.Args[1] {
	case "diff":
		if len(os.Args) != 5 {
			usage()
		}
		stats, err := delta.GenerateFiles(os.Args[2], os.Args[3], os.Args[4])
		if err != nil {
			fmt.Fprintf(os.Stderr, "diff failed: %v\n", err)
			os.Exit(1)
		}
		_ = json.NewEncoder(os.Stdout).Encode(stats)
	case "apply":
		if len(os.Args) != 5 {
			usage()
		}
		if err := delta.ApplyFiles(os.Args[2], os.Args[3], os.Args[4]); err != nil {
			fmt.Fprintf(os.Stderr, "apply failed: %v\n", err)
			os.Exit(1)
		}
	case "sha256":
		if len(os.Args) != 3 {
			usage()
		}
		f, err := os.Open(os.Args[2])
		if err != nil {
			fmt.Fprintf(os.Stderr, "sha256 failed: %v\n", err)
			os.Exit(1)
		}
		defer f.Close()
		h := sha256.New()
		if _, err := io.Copy(h, f); err != nil {
			fmt.Fprintf(os.Stderr, "sha256 failed: %v\n", err)
			os.Exit(1)
		}
		fmt.Printf("%x\n", h.Sum(nil))
	default:
		usage()
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: lifeos-delta <diff old new patch | apply old patch out | sha256 file>")
	os.Exit(2)
}
