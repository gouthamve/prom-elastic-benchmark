package main

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"

	"github.com/oklog/ulid"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/prometheus/storage"
	"github.com/prometheus/prometheus/tsdb"
)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: promcompact <data-dir>")
		os.Exit(2)
	}
	dataDir := os.Args[1]
	logger := slog.New(slog.NewTextHandler(os.Stderr, nil))

	entries, err := os.ReadDir(dataDir)
	must(err)
	var dirs []string
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		if _, err := ulid.ParseStrict(e.Name()); err != nil {
			continue
		}
		p := filepath.Join(dataDir, e.Name())
		if _, err := os.Stat(filepath.Join(p, "meta.json")); err != nil {
			continue
		}
		dirs = append(dirs, p)
	}
	if len(dirs) < 2 {
		fmt.Fprintf(os.Stderr, "found %d blocks, nothing to do\n", len(dirs))
		return
	}
	fmt.Fprintf(os.Stderr, "compacting %d blocks\n", len(dirs))

	c, err := tsdb.NewLeveledCompactor(
		context.Background(),
		prometheus.NewRegistry(),
		logger,
		[]int64{1 << 62},
		nil,
		storage.NewCompactingChunkSeriesMerger(storage.ChainedSeriesMerge),
	)
	must(err)

	uids, err := c.Compact(dataDir, dirs, nil)
	must(err)
	fmt.Fprintf(os.Stderr, "wrote %d new block(s): %v\n", len(uids), uids)

	for _, d := range dirs {
		must(os.RemoveAll(d))
	}
}

func must(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}
